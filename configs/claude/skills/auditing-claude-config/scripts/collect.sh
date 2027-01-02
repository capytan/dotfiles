#!/usr/bin/env bash
# Collect Claude Code six-layer configuration data for the auditing-claude-config skill.
# Subagents read the dump by path instead of getting it pasted, so redaction has to happen here.
# Per-run files keep concurrent audits apart; day-old dumps are removed so they don't pile up.

set +e  # Best-effort collection — keep going if individual probes fail.

P="$(pwd)"
# Claude Code names the project directory by replacing every non-alphanumeric character of the cwd with "-"
PROJECT_DIR="$HOME/.claude/projects/$(printf '%s' "$P" | sed 's|[^A-Za-z0-9]|-|g')"
TMP_BASE="${TMPDIR:-/tmp}"
umask 077
find "${TMP_BASE%/}" -maxdepth 1 -name 'claude-config-audit.*' -user "$(id -u)" -mtime +0 -exec rm -f {} + 2>/dev/null
OUT=$(mktemp "${TMP_BASE%/}/claude-config-audit.XXXXXX") || exit 1

# The python block also runs this, to flag rules and hooks that appear to embed a credential
REDACT_PL='
    s/((?:\x22|\x27)?[\w.-]*(?:token|secret|passw(?:or)?d|api[_-]?key|authorization|credential|private[_-]?key)[\w.-]*(?:\x22|\x27)?\s*(?:=|:\s|(?<=[\x22\x27]):)\s*)(\x22[^\x22]*\x22|\x27[^\x27]*\x27|(?:bearer\s+)?[\w.\/+=-]{6,})/${1}"[REDACTED]"/gi;
    s/(bearer\s+)[\w.~+\/-]{16,}/${1}[REDACTED]/gi;
    s/(?:sk-[\w-]{16,}|AIza[\w-]{35}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_\w{20,}|xox[abeposr][-.][A-Za-z0-9-]{10,}|(?:AKIA|ASIA)[0-9A-Z]{16})/[REDACTED]/g;
    s/((?:mongodb(?:\+srv)?|postgres(?:ql)?|mysql|redis):\/\/[^\s:\/]+:)[^\s@]+@/${1}[REDACTED]@/gi;
    # PEM keys span lines; with no END marker the rest of the dump is dropped
    if (/-----BEGIN [A-Z ]*PRIVATE KEY-----/ .. /-----END [A-Z ]*PRIVATE KEY-----/) { $_ = /-----BEGIN / ? "[REDACTED PRIVATE KEY]\n" : "" }
'
redact() { perl -pe "$REDACT_PL"; }

# wc -w barely counts Japanese, and wc -m counts bytes under the C locale.
# The token estimate takes a non-ASCII character as 1 token and 4 ASCII characters as 1.
size() {
  perl -CSD -0777 -ne '$c = length; $n = () = /[^\x00-\x7F]/g }{ printf "chars=%d est_tok=%d\n", $c, $n + ($c - $n) / 4' 2>/dev/null
}

# find -L, because skills/ or a single skill in it can be a symlink.
# Indented lines after "description:" belong to it (block and folded scalars).
desc_lines() {
  awk '{ sub(/\r$/, "") }
       NR == 1 { if ($0 != "---") exit; next }
       /^---/ { exit }
       /^description:/ { print FILENAME ":" $0; d = 1; next }
       d && /^([ \t]|$)/ { print; next }
       { d = 0 }' "$1"
}

desc_text() {
  sed -e 's/^[^:]*:description:[[:space:]]*[|>][-+0-9]*[[:space:]]*$//' -e 's/^[^:]*:description:[[:space:]]*//' -e 's/^[[:space:]]*//'
}

linked() {
  [ -L "$1" ] || [ -L "$(dirname "$1")" ] || [ -L "$2" ] || [ -L "$(dirname "$2")" ]
}

skill_desc() {
  find -L "$P/.claude/skills" "$HOME/.claude/skills" -name SKILL.md 2>/dev/null | sort -u | while IFS= read -r f; do
    desc_lines "$f"
  done
}

collect() {

echo "=== TIER METRICS ==="
# A bare repository beside its worktrees exits 0 and prints "false".
if [ "$(git -C "$P" rev-parse --is-inside-work-tree 2>/dev/null)" = true ]; then
  echo "project_files: $(git -C "$P" ls-files | wc -l)"
else
  # The largest tier starts above 5000, so stop there instead of walking a whole home directory.
  # NUL-separated, because a file name can contain a newline
  N=$(find "$P" -mindepth 1 \( -name .git -o -name .bare -o -name node_modules -o -name dist -o -name build \) -prune -o -type f -print0 2>/dev/null | LC_ALL=C tr -dc '\000' | head -c 5001 | wc -c)
  if [ "$N" -gt 5000 ]; then echo "project_files: 5000+ (stopped counting)"; else echo "project_files: $N"; fi
fi
echo "contributors: $(git -C "$P" log -n 500 --format='%ae' 2>/dev/null | sort -u | wc -l)"
echo "ci_workflows:  $(ls "$P/.github/workflows/"*.yml "$P/.github/workflows/"*.yaml 2>/dev/null | wc -l)"
echo "skills:        $(find "$P/.claude/skills" -name "SKILL.md" 2>/dev/null | grep -v '/auditing-claude-config/SKILL.md' | wc -l)"
echo "claude_md_lines: $(wc -l < "$P/CLAUDE.md" 2>/dev/null)"

echo "=== CLAUDE.md (global) ===" ; cat ~/.claude/CLAUDE.md 2>/dev/null || echo "(none)"
echo "=== CLAUDE.md (local) ===" ; cat "$P/CLAUDE.md" 2>/dev/null || echo "(none)"
echo "=== rules/ ===" ; find "$P/.claude/rules" -name "*.md" 2>/dev/null | while IFS= read -r f; do echo "--- $f ---"; cat "$f"; done
echo "=== skill descriptions ===" ; skill_desc
echo "=== STARTUP CONTEXT ESTIMATE ==="
echo "global_claude: $(cat ~/.claude/CLAUDE.md 2>/dev/null | size)"
echo "local_claude: $(cat "$P/CLAUDE.md" 2>/dev/null | size)"
echo "rules: $(find "$P/.claude/rules" -name "*.md" 2>/dev/null | while IFS= read -r f; do cat "$f"; done | size)"
echo "skill_desc: $(skill_desc | desc_text | size)"
PROJECT="$P" REDACT_PL="$REDACT_PL" command python3 - <<'PY' 2>/dev/null || echo "(unavailable: python3 failed; hooks, MCP, and allowedTools not collected)"
import collections, json, os, re, shlex, subprocess

project = os.environ['PROJECT']

def load(path):
    try:
        with open(path, encoding='utf-8') as f:
            text = f.read()
        if not text.strip():
            return {}, '(empty file)'
        data = json.loads(text)
    except FileNotFoundError:
        return {}, '(no file)'
    except Exception as e:
        return {}, f'(cannot load: {e})'
    if not isinstance(data, dict):
        return {}, '(unexpected type: the top level is not an object)'
    return data, None

scopes, seen = [], set()
for scope, path in (('user', os.path.expanduser('~/.claude/settings.json')),
                    ('project', project + '/.claude/settings.json'),
                    ('local', project + '/.claude/settings.local.json')):
    # In $HOME the user and project paths are the same file
    real = os.path.realpath(path)
    if real in seen:
        continue
    seen.add(real)
    data, error = load(path)
    scopes.append((f'--- {scope}: {path} ---', data, error))

def get(d, key, *types):
    v = d.get(key) if isinstance(d, dict) else None
    return v if isinstance(v, types) else types[0]()

# Commands and rules can carry secrets that redact() does not recognize, so only
# program names, tool names, and fixed labels are printed, never arguments.
def program(word):
    if '=' in word:
        return '(env assignment)'
    name = word.replace('"', '').replace("'", '').rsplit('/', 1)[-1]
    return name if re.fullmatch(r'[A-Za-z0-9_.-]{1,60}', name) else '(other)'

def has_secret(text):
    try:
        out = subprocess.run(['perl', '-pe', os.environ['REDACT_PL']], input=text.encode('utf-8', 'replace'),
                             stdout=subprocess.PIPE, check=True).stdout
    except (OSError, subprocess.CalledProcessError):
        return False
    return out != text.encode('utf-8', 'replace')

def hook_summary(hook):
    out = {}
    if hook.get('type') in ('command', 'http', 'prompt', 'agent', 'mcp_tool'):
        out['type'] = hook['type']
    for key in ('timeout', 'async', 'once'):
        if isinstance(hook.get(key), (bool, int, float)):
            out[key] = hook[key]
    command = hook.get('command')
    flags = []
    if isinstance(command, str) and command.split():
        words = command.split()
        out['program'] = program(words[0])
        scripts = ('.sh', '.py', '.js', '.mjs', '.ts', '.rb')
        if out['program'].endswith(scripts):
            out['script'] = out['program']
        elif out['program'] in ('bash', 'sh', 'zsh', 'python3', 'python', 'node') and len(words) > 1:
            script = program(words[1])
            if script.endswith(scripts):
                out['script'] = script
        flags = [label for label, pattern in (
            ('runs_tests', r'\b(pytest|vitest|jest|rspec|phpunit|bats)\b'
                           r'|\b(npm|pnpm|yarn|bun|go|cargo|make|rails|gradle|mvn)\s+(run\s+)?tests?\b'
                           r'|(\btests?[-_][\w-]*|[\w-]+[-_]tests?)\.(sh|py|js|ts|rb)\b'),
            ('limits_output', r'\|\s*(head|tail)\b'),
            ('discards_errors', r'(2>|&>)\s*/dev/null|/dev/null\s+2>&1|\|\|\s*(true\b|:(\s|;|$))'),
            ('uses_file_path', r'CLAUDE_TOOL_INPUT_FILE_PATH'),
        ) if re.search(pattern, command)]
    secret = any(has_secret(v if isinstance(v, str) else json.dumps(v))
                 for v in (command, hook.get('url'), hook.get('headers')) if v)
    if secret:
        flags.append('possible-secret')
    if 'program' in out or flags:
        out['flags'] = flags
    return out

def hooks_summary(hooks):
    out = {}
    for event, entries in hooks.items():
        rows = []
        for entry in entries if isinstance(entries, list) else []:
            row = {}
            matcher = get(entry, 'matcher', str)
            if matcher:
                row['matcher'] = matcher if re.fullmatch(r'[\w|.*?^$()-]{1,200}', matcher) else '(other)'
            row['hooks'] = [hook_summary(h) for h in get(entry, 'hooks', list) if isinstance(h, dict)]
            rows.append(row)
        out[event if re.fullmatch(r'\w{1,40}', event) else '(other)'] = rows
    return out

# An allow rule is dangerous when the commands it matches run with more privilege,
# delete or overwrite files, or rewrite or remove what a remote has. Only sudo, rm,
# output redirects, and git push are judged, on each command the rule names, not on
# words that merely appear in it.
# Commands that run another command, with their options that take a value
WRAPPERS = {'env': ('-u', '-C'), 'nohup': (), 'time': (), 'command': (), 'exec': ('-a',), 'nice': ('-n',),
            'timeout': ('-s', '-k'), 'xargs': ('-n', '-I', '-P', '-L', '-d', '-E', '-s'),
            'sudo': ('-u', '-g', '-C', '-D', '-p', '-h', '-r', '-t', '-U')}
SEPARATORS = {';', '&', '&&', '|', '||', '|&', '(', ')', '-exec', '-execdir'}

def tokens(spec):
    lexer = shlex.shlex(spec, posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    try:
        return list(lexer)
    except ValueError:
        return spec.split()

def command_flags(words, flags):
    while words:
        word = words.pop(0)
        if re.match(r'\w+=', word):
            continue
        name = word.rsplit('/', 1)[-1]
        # "rm*" also matches "rm" followed by any arguments
        if len(name) > 1 and name.endswith('*'):
            name, words = name[:-1], ['*'] + words
        if name not in WRAPPERS:
            break
        if name == 'sudo':
            flags.add('sudo')
        while words and (words[0].startswith('-') or re.fullmatch(r'\d+[smhd]?', words[0])):
            if words.pop(0) in WRAPPERS[name] and words:
                words.pop(0)
    else:
        return
    if name == '*':
        flags.add('any-command')
    elif name in ('bash', 'sh', 'zsh'):
        if words == ['*']:
            flags.add('any-command')
        elif len(words) > 1 and re.fullmatch(r'-[a-z]*c', words[0]):
            scan(words[1], flags)
    elif name == 'rm':
        options = [w for w in words if w.startswith('-')]
        targets = [w for w in words if not w.startswith('-')]
        open_option = any(o.endswith('*') for o in options)
        any_target = open_option or any(t in ('*', '.', '..', './*', '../*', '.*') for t in targets)
        root = any(re.fullmatch(r'(/|~|\$HOME|\$\{HOME\})/?\*?', t) for t in targets)
        # A bare "*" also matches "-r"
        if any(re.match(r'-[a-zA-Z]*[rR]|--recursive', o) for o in options) or '*' in targets or open_option:
            flags.add('recursive-delete')
        if any_target:
            flags.add('any-target')
        if root:
            flags.add('targets-root-or-home')
    elif name == 'git':
        while words and words[0].startswith('-'):
            if words.pop(0) in ('-C', '-c') and words:
                words.pop(0)
        if not words:
            return
        sub, args = words[0], words[1:]
        if sub in ('*', 'push*') or (sub == 'push' and '*' in args):
            flags.update(('force-push', 'any-ref'))
        if sub == 'push':
            if any(re.match(r'--(force|mirror|delete|prune)|-[a-zA-Z]*[fd]|[+:]', a) for a in args):
                flags.add('force-push')
                # With no ref after the remote, the current branch is pushed, which can be main
                if len([a for a in args if not a.startswith('-')]) < 2 or {'--all', '--mirror'} & set(args):
                    flags.add('any-ref')
            if any(re.search(r'(^|[:/+])(main|master)\*?$', a) for a in args):
                flags.add('names-main')

def scan(spec, flags):
    # "cmd:*" is the older spelling of "cmd *"
    if spec.endswith(':*'):
        spec = spec[:-2] + ' *'
    words, command = tokens(spec), []
    while words:
        word = words.pop(0)
        if '>' in word and set(word) <= set('<>&|'):
            target = words.pop(0) if words else ''
            if command and command[-1].isdigit():
                command.pop()
            if target != '/dev/null' and not (word == '>&' and re.fullmatch(r'\d+|-', target)):
                flags.add('redirect')
        elif word in SEPARATORS:
            command_flags(command, flags)
            command = []
        else:
            command.append(word)
    command_flags(command, flags)

ORDER = ('any-command', 'sudo', 'recursive-delete', 'any-target', 'targets-root-or-home',
         'redirect', 'force-push', 'any-ref', 'names-main', 'possible-secret')

def rule_summary(rule):
    m = re.fullmatch(r'([A-Za-z_][\w*-]*)(?:\((.*)\))?', rule if isinstance(rule, str) else '', re.S)
    if not m:
        return '(unparsed)'
    tool, spec = m.group(1), m.group(2)
    if spec is None:
        return f'{tool} [any-command]' if tool == 'Bash' else tool
    flags, head = set(), ''
    if tool == 'Bash':
        words = spec.split()
        head = program(words[0].split(':')[0]) + ' ' if words and words[0] != '*' else ''
        scan(spec, flags)
    if has_secret(spec):
        flags.add('possible-secret')
    wildcard = '*' if '*' in spec else ''
    labels = sorted(flags, key=ORDER.index)
    return f'{tool}({head}…{wildcard})' + (f' [{", ".join(labels)}]' if labels else '')

# Values in env are often credentials, so only the key names are printed.
print('=== env keys ===')
for header, d, error in scopes:
    print(header)
    keys = [k if re.fullmatch(r'\w{1,80}', k) else '(other)' for k in get(d, 'env', dict)]
    print(error or '\n'.join(keys) or '(none)')

print('=== hooks ===')
for header, d, error in scopes:
    print(header)
    print(error or json.dumps(hooks_summary(get(d, 'hooks', dict)), indent=2))

# MCP servers live in ~/.claude.json (local and user scope) and .mcp.json (project scope);
# settings files do not define them. Only names, scopes, and types are printed.
print('=== MCP ===')

def git_path(*args):
    try:
        r = subprocess.run(['git', '-C', project, 'rev-parse', *args],
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, universal_newlines=True)
    except OSError:
        return ''
    return r.stdout.rstrip('\n') if r.returncode == 0 else ''

# Claude Code keys local scope by the main checkout's root, also from a worktree or a subdirectory
common = git_path('--path-format=absolute', '--git-common-dir')
root = os.path.dirname(common) if os.path.basename(common) == '.git' else git_path('--show-toplevel') or project
root = os.path.realpath(root)

state_path = os.path.expanduser('~/.claude.json')
state, state_error = load(state_path)
entry = next((v for k, v in get(state, 'projects', dict).items()
              if isinstance(v, dict) and os.path.realpath(k) == root), {})

# Highest precedence first; .mcp.json is also read from parent directories, nearest first
sources = [('local', f'{state_path} projects[{root}]', entry, state_error)]
directory = os.path.realpath(project)
while True:
    path = os.path.join(directory, '.mcp.json')
    data, error = load(path)
    if error != '(no file)':
        sources.append(('project', path, data, error))
    if directory == os.path.dirname(directory):
        break
    directory = os.path.dirname(directory)
if not any(s[0] == 'project' for s in sources):
    sources.append(('project', os.path.join(project, '.mcp.json'), {}, '(no file)'))
sources.append(('user', state_path, state, state_error))

def names_in(key):
    return {x for d in [entry] + [d for _, d, _ in scopes] for x in get(d, key, list) if isinstance(x, str)}

disabled, rejected, approved = names_in('disabledMcpServers'), names_in('disabledMcpjsonServers'), names_in('enabledMcpjsonServers')
approve_all = any(d.get('enableAllProjectMcpServers') is True for _, d, _ in scopes)

def label(name):
    return name if re.fullmatch(r'[\w .:@-]{1,80}', name) else '(other)'

def transport(definition):
    if not isinstance(definition, dict):
        return '(invalid: not an object)'
    kind = definition.get('type')
    if kind is None:
        return '(invalid: url without type)' if 'url' in definition else 'stdio'
    kind = 'http' if kind == 'streamable-http' else kind
    return kind if kind in ('stdio', 'http', 'sse', 'ws', 'sdk') else '(other)'

seen, active, rows, unreadable = set(), {}, [], False
for scope, path, data, error in sources:
    print(f'--- {scope}: {path} ---')
    defined = data.get('mcpServers', {})
    if not error and not isinstance(defined, dict):
        defined, error = {}, '(unexpected type: mcpServers is not an object)'
    unreadable = unreadable or error not in (None, '(no file)')
    print(error or f'defined: {len(defined)}')
    for name, definition in ({} if error else defined).items():
        status = 'enabled'
        if scope == 'project':
            status = 'rejected' if name in rejected else 'approved' if approve_all or name in approved else 'pending-approval'
        if name in disabled:
            status = 'disabled'
        if name in seen:
            status = 'shadowed'
        elif status not in ('rejected', 'disabled'):
            active[name] = definition
        seen.add(name)
        rows.append(f'server={label(name)} scope={scope} type={transport(definition)} status={status}')

n = len(active)
incomplete = ', incomplete: a source could not be read' if unreadable else ''
print(f'servers({n}{incomplete}):', ', '.join(label(name) for name in active))
for row in rows:
    print(row)
for header, d, error in scopes:
    if error not in (None, '(no file)'):
        print(f'approval settings not read: {header} {error}')
    if get(d, 'mcpServers', dict):
        print(f'ignored (Claude Code does not read mcpServers from settings): {header} {len(d["mcpServers"])} server(s)')
print('not collected: plugin servers, claude.ai connectors, managed servers')
est = n * 25 * 200
print(f'est_tok: ~{est} ({round(est/2000)}% of 200K; assumes 25 tools/server x 200 tokens, directional only)')

# Directory values come from args or a config object, so only their kind is printed
def directory_kind(value):
    if not isinstance(value, str):
        return 'not-a-string'
    home = os.path.realpath(os.path.expanduser('~'))
    path = os.path.realpath(os.path.expanduser(value)) if value.startswith(('/', '~')) else ''
    if not path:
        return 'relative'
    if path == '/':
        return 'filesystem-root'
    if path == home:
        return 'home'
    if path == root or path.startswith(root + os.sep):
        return 'in-project'
    return 'under-home' if path.startswith(home + os.sep) else 'outside-home'

print('=== MCP FILESYSTEM ===')
fs = active.get('filesystem')
found = None
if isinstance(fs, dict):
    found = fs.get('allowedDirectories') or get(fs, 'config', dict).get('allowedDirectories')
    if not found:
        args = [v for v in get(fs, 'args', list) if isinstance(v, str)]
        flag = next((i for i, v in enumerate(args[:-1]) if v in ('--allowed-directories', '--allowedDirectories')), None)
        found = [args[flag + 1]] if flag is not None else [v for v in args if v.startswith('/') or (v.startswith('~') and len(v) > 1)]
print('filesystem_present:', 'yes' if 'filesystem' in active else 'unknown (a source could not be read)' if unreadable else 'no')
if not found:
    print('allowedDirectories: (missing or not detected)')
elif not isinstance(found, list):
    print('allowedDirectories: (unexpected type)')
else:
    print(f'allowedDirectories: {len(found)} ({", ".join(sorted({directory_kind(v) for v in found}))})')

print('=== allowedTools count ===')
for header, d, error in scopes:
    allow = get(get(d, 'permissions', dict), 'allow', list)
    print(header)
    kinds = collections.Counter(rule_summary(r) for r in allow)
    print(error or '\n'.join([f'count: {len(allow)}', *(f'{k} x{n}' for k, n in sorted(kinds.items()))]))
PY
echo "=== NESTED CLAUDE.md ===" ; find "$P" -maxdepth 4 -name "CLAUDE.md" -not -path "$P/CLAUDE.md" -not -path "*/.git/*" -not -path "*/node_modules/*" 2>/dev/null || echo "(none)"
echo "=== GITIGNORE ==="
_GITIGNORE_HIT=$(git -C "$P" check-ignore -v .claude/settings.local.json 2>/dev/null || true)
if [ -n "$_GITIGNORE_HIT" ]; then
  _GITIGNORE_SOURCE=${_GITIGNORE_HIT%%:*}
  case "$_GITIGNORE_SOURCE" in
    .gitignore|.claude/.gitignore)
      echo "settings.local.json: gitignored"
      ;;
    *)
      echo "settings.local.json: ignored only by non-project rule ($_GITIGNORE_SOURCE) -- add a repo-local ignore rule"
      ;;
  esac
else
  echo "settings.local.json: NOT gitignored -- risk of committing tokens/credentials"
fi
echo "=== HANDOFF.md ===" ; cat "$P/HANDOFF.md" 2>/dev/null || echo "(none)"
echo "=== MEMORY.md ===" ; head -50 "$PROJECT_DIR/memory/MEMORY.md" 2>/dev/null || echo "(none)"

echo "=== CONVERSATION FILES ==="
CONVO_DIR=$PROJECT_DIR
ls -lhS "$CONVO_DIR"/*.jsonl 2>/dev/null | head -10

echo "=== CONVERSATION EXTRACT (up to 3 most recent, confidence improves with more files) ==="
# Skip the active session, it may still be incomplete.
_PREV_FILES=$(ls -t "$CONVO_DIR"/*.jsonl 2>/dev/null | tail -n +2 | head -3)
if [ -n "$_PREV_FILES" ]; then
  echo "sampled_files: $(echo "$_PREV_FILES" | wc -l | tr -d ' ') (fewer than 3 means low confidence)"
  echo "$_PREV_FILES" | while IFS= read -r F; do
    [ -f "$F" ] || continue
    echo "--- file: $F ---"
    if ! command -v jq >/dev/null 2>&1; then
      echo "(unavailable: jq not installed)"
      continue
    fi
    head -c 2097152 "$F" | jq -r '
      if .type == "user" then "USER: " + ((.message.content // "") | if type == "array" then map(select(.type == "text") | .text) | join(" ") else . end)
      elif .type == "assistant" then
        "ASSISTANT: " + ((.message.content // []) | map(select(.type == "text") | .text) | join("\n"))
      else empty
      end
    ' 2>/dev/null | grep -v "^ASSISTANT: $" | head -300
  done
else
  echo "(no conversation files)"
fi

echo "=== MCP ACCESS DENIALS ==="
ls -t "$CONVO_DIR"/*.jsonl 2>/dev/null | head -5 | while IFS= read -r F; do
  head -c 1048576 "$F" | grep -Em 2 'Access denied - path outside allowed directories|tool-results/.+ not in ' 2>/dev/null
done | head -20

# --- Skill scan ---
# Exclude self by frontmatter name, stable across install paths.
SELF_SKILL=$( (grep -rl '^name: auditing-claude-config$' "$P/.claude/skills" "$HOME/.claude/skills" 2>/dev/null || true) | grep 'SKILL.md' | head -1)
[ -z "$SELF_SKILL" ] && SELF_SKILL="auditing-claude-config/SKILL.md"

echo "=== SKILL INVENTORY ==="
for DIR in "$P/.claude/skills" "$HOME/.claude/skills"; do
  [ -d "$DIR" ] || continue
  find -L "$DIR" -name "SKILL.md" 2>/dev/null | grep -v "$SELF_SKILL" | while IFS= read -r f; do
    SIZE=$(size < "$f")
    DESC=$(desc_lines "$f" | desc_text | size)
    IS_LINK="no"; LINK_TARGET=""
    SKILL_DIR=$(dirname "$f")
    if linked "$f" "$DIR"; then
      IS_LINK="yes"; LINK_TARGET=$(readlink -f "$SKILL_DIR")
    fi
    echo "path=$f $SIZE desc_${DESC%% *} symlink=$IS_LINK target=$LINK_TARGET"
  done
done

echo "=== SKILL FRONTMATTER ==="
for DIR in "$P/.claude/skills" "$HOME/.claude/skills"; do
  [ -d "$DIR" ] || continue
  find -L "$DIR" -name "SKILL.md" 2>/dev/null | grep -v "$SELF_SKILL" | while IFS= read -r f; do
    if head -1 "$f" | grep -q '^---'; then
      echo "frontmatter=yes path=$f"
      tr -d '\r' < "$f" | sed -n '2,/^---$/p' | head -10
    else
      echo "frontmatter=MISSING path=$f"
    fi
  done
done

echo "=== SKILL SYMLINK PROVENANCE ==="
for DIR in "$P/.claude/skills" "$HOME/.claude/skills"; do
  [ -d "$DIR" ] || continue
  { find -L "$DIR" -name "SKILL.md" 2>/dev/null | grep -v "$SELF_SKILL" | while IFS= read -r f; do
      linked "$f" "$DIR" && printf '%s\t%s\n' "$(basename "$(dirname "$f")")" "$(dirname "$(readlink -f "$f")")"
    done
    find "$DIR/" -maxdepth 1 -type l ! -exec test -e {} \; -print 2>/dev/null | while IFS= read -r link; do
      printf '%s\t(broken link)\n' "$(basename "$link")"
    done
  } | while IFS=$'\t' read -r NAME TARGET; do
    echo "link=$NAME target=$TARGET"
    [ -d "$TARGET" ] || continue
    if [ "$(git -C "$TARGET" rev-parse --is-inside-work-tree 2>/dev/null)" = true ]; then
      # A remote URL can carry a token in its user part or query
      REMOTE=$(git -C "$TARGET" remote get-url origin 2>/dev/null | sed -e 's|://[^/]*@|://|' -e 's|[?#].*$||')
      COMMIT=$(git -C "$TARGET" rev-parse --short HEAD 2>/dev/null)
      echo "  git_remote=${REMOTE:-unknown} commit=${COMMIT:-unknown} repo_path=$(git -C "$TARGET" rev-parse --show-prefix 2>/dev/null)"
    else
      echo "  git_remote=(not in a git repository)"
    fi
  done
done

echo "=== SKILL FULL CONTENT (sample: up to 5 skills, 80 lines each) ==="
{ for DIR in "$P/.claude/skills" "$HOME/.claude/skills"; do
    [ -d "$DIR" ] || continue
    find -L "$DIR" -name "SKILL.md" 2>/dev/null | grep -v "$SELF_SKILL"
  done
} | head -5 | while IFS= read -r f; do
  echo "--- FULL: $f ---"
  head -80 "$f"
done
}

collect | redact >> "$OUT"
echo "output: $OUT"
awk '/^=== TIER METRICS ===$/ { p = 1; print; next } /^=== / && p { exit } p' "$OUT"
