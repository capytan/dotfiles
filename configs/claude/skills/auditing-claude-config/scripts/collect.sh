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

redact() {
  perl -pe '
    s/((?:\x22|\x27)?[\w.-]*(?:token|secret|passw(?:or)?d|api[_-]?key|authorization|credential|private[_-]?key)[\w.-]*(?:\x22|\x27)?\s*(?:=|:\s|(?<=[\x22\x27]):)\s*)(\x22[^\x22]*\x22|\x27[^\x27]*\x27|(?:bearer\s+)?[\w.\/+=-]{6,})/${1}"[REDACTED]"/gi;
    s/(bearer\s+)[\w.~+\/-]{16,}/${1}[REDACTED]/gi;
    s/(?:sk-[\w-]{16,}|AIza[\w-]{35}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_\w{20,}|xox[abeposr][-.][A-Za-z0-9-]{10,}|(?:AKIA|ASIA)[0-9A-Z]{16})/[REDACTED]/g;
    s/((?:mongodb(?:\+srv)?|postgres(?:ql)?|mysql|redis):\/\/[^\s:\/]+:)[^\s@]+@/${1}[REDACTED]@/gi;
    # PEM keys span lines; with no END marker the rest of the dump is dropped
    if (/-----BEGIN [A-Z ]*PRIVATE KEY-----/ .. /-----END [A-Z ]*PRIVATE KEY-----/) { $_ = /-----BEGIN / ? "[REDACTED PRIVATE KEY]\n" : "" }
  '
}

# wc -w barely counts Japanese, and wc -m counts bytes under the C locale.
# The token estimate takes a non-ASCII character as 1 token and 4 ASCII characters as 1.
size() {
  perl -CSD -0777 -ne '$c = length; $n = () = /[^\x00-\x7F]/g }{ printf "chars=%d est_tok=%d\n", $c, $n + ($c - $n) / 4' 2>/dev/null
}

# find -L, because skills/ or a single skill in it can be a symlink.
# Indented lines after "description:" belong to it (block and folded scalars).
skill_desc() {
  find -L "$P/.claude/skills" "$HOME/.claude/skills" -name SKILL.md 2>/dev/null | sort -u | while IFS= read -r f; do
    awk 'NR == 1 { if ($0 != "---") exit; next }
         /^---/ { exit }
         /^description:/ { print FILENAME ":" $0; d = 1; next }
         d && /^([ \t]|$)/ { print; next }
         { d = 0 }' "$f"
  done
}

collect() {

echo "=== TIER METRICS ==="
# A bare repository beside its worktrees exits 0 and prints "false".
if [ "$(git -C "$P" rev-parse --is-inside-work-tree 2>/dev/null)" = true ]; then
  echo "project_files: $(git -C "$P" ls-files | wc -l)"
else
  # The largest tier starts above 5000, so stop there instead of walking a whole home directory.
  N=$(find "$P" -mindepth 1 \( -name .git -o -name .bare -o -name node_modules -o -name dist -o -name build \) -prune -o -type f -print 2>/dev/null | head -n 5001 | wc -l)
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
echo "skill_desc: $(skill_desc | sed -e 's/^[^:]*:description:[[:space:]]*//' -e 's/^[[:space:]]*//' | size)"
PROJECT="$P" command python3 - <<'PY' 2>/dev/null || echo "(unavailable: python3 failed; hooks, MCP, and allowedTools not collected)"
import collections, json, os, re

project = os.environ['PROJECT']
scopes, seen = [], set()
for scope, path in (('user', os.path.expanduser('~/.claude/settings.json')),
                    ('project', project + '/.claude/settings.json'),
                    ('local', project + '/.claude/settings.local.json')):
    # In $HOME the user and project paths are the same file
    real = os.path.realpath(path)
    if real in seen:
        continue
    seen.add(real)
    data, error = {}, None
    try:
        with open(path, encoding='utf-8') as f:
            data = json.load(f)
    except FileNotFoundError:
        error = '(no file)'
    except Exception as e:
        error = f'(cannot load: {e})'
    if not isinstance(data, dict):
        data, error = {}, '(unexpected type: the top level is not an object)'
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

def hook_summary(hook):
    out = {}
    if hook.get('type') in ('command', 'http', 'prompt', 'agent', 'mcp_tool'):
        out['type'] = hook['type']
    for key in ('timeout', 'async', 'once'):
        if isinstance(hook.get(key), (bool, int, float)):
            out[key] = hook[key]
    command = hook.get('command')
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
        out['flags'] = [label for label, pattern in (
            ('runs_tests', r'\b(pytest|vitest|jest|rspec|phpunit|bats)\b'
                           r'|\b(npm|pnpm|yarn|bun|go|cargo|make|rails|gradle|mvn)\s+(run\s+)?tests?\b'
                           r'|(\btests?[-_][\w-]*|[\w-]+[-_]tests?)\.(sh|py|js|ts|rb)\b'),
            ('limits_output', r'\|\s*(head|tail)\b'),
            ('discards_errors', r'(2>|&>)\s*/dev/null|/dev/null\s+2>&1|\|\|\s*(true\b|:(\s|;|$))'),
            ('uses_file_path', r'CLAUDE_TOOL_INPUT_FILE_PATH'),
        ) if re.search(pattern, command)]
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

def rule_summary(rule):
    m = re.fullmatch(r'([A-Za-z_][\w*-]*)(?:\((.*)\))?', rule if isinstance(rule, str) else '', re.S)
    if not m:
        return '(unparsed)'
    tool, spec = m.group(1), m.group(2)
    if spec is None:
        return tool
    flags, head = [], ''
    if tool == 'Bash':
        words = spec.split()
        head = program(words[0].split(':')[0]) + ' ' if words and words[0] != '*' else ''
        flags = [label for label, pattern in (
            ('sudo', r'\bsudo\b'),
            # "rm *" and "rm:*" allow the recursive form too
            ('recursive-delete', r'\brm\b[^;&|]*?\s(-[a-zA-Z]*[rR]|--recursive)|\brm(\s+|:)?\*$'),
            ('targets-root-or-home', r'\brm\b[^;&|]*?\s["\']?(/|~|\$HOME|\$\{HOME\})["\']?/?(\*|:\*)?["\']?(\s|$)'),
            ('redirect', r'>'),
            ('force-push', r'\bpush\b.*(\s-[a-zA-Z]*f|--force)'),
            ('names-main', r'\bpush\b.*\b(main|master)\b'),
        ) if re.search(pattern, spec)]
    wildcard = '*' if '*' in spec else ''
    return f'{tool}({head}…{wildcard})' + (f' [{", ".join(flags)}]' if flags else '')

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

print('=== MCP ===')
s, names = {}, []
for _, d, _ in scopes:
    v = get(d, 'mcpServers', dict) or get(d, 'enabledMcpjsonServers', list, dict)
    if isinstance(v, dict):
        s.update(v)
    names += [x for x in v if isinstance(x, str) and x not in names]
n = len(names)
print(f'servers({n}):', ', '.join(names))
est = n * 25 * 200
print(f'est_tok: ~{est} ({round(est/2000)}% of 200K; assumes 25 tools/server x 200 tokens, directional only)')

print('=== MCP FILESYSTEM ===')
if set(names) - set(s) and 'filesystem' not in s:
    print('filesystem_present: (array format -- check .mcp.json)')
    print('allowedDirectories: (not detectable)')
else:
    fs = s.get('filesystem')
    a = []
    if isinstance(fs, dict):
        a = fs.get('allowedDirectories') or (fs.get('config', {}).get('allowedDirectories') if isinstance(fs.get('config'), dict) else [])
        if not a and isinstance(fs.get('args'), list):
            args = [v for v in fs['args'] if isinstance(v, str)]
            for i, v in enumerate(args):
                if v in ('--allowed-directories', '--allowedDirectories') and i+1 < len(args):
                    a = [args[i+1]]
                    break
            if not a:
                a = [v for v in args if v.startswith('/') or (v.startswith('~') and len(v) > 1)]
    print('filesystem_present:', 'yes' if fs else 'no')
    print('allowedDirectories:', a or '(missing or not detected)')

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
    IS_LINK="no"; LINK_TARGET=""
    SKILL_DIR=$(dirname "$f")
    if [ -L "$SKILL_DIR" ]; then
      IS_LINK="yes"; LINK_TARGET=$(readlink -f "$SKILL_DIR")
    fi
    echo "path=$f $SIZE symlink=$IS_LINK target=$LINK_TARGET"
  done
done

echo "=== SKILL FRONTMATTER ==="
for DIR in "$P/.claude/skills" "$HOME/.claude/skills"; do
  [ -d "$DIR" ] || continue
  find -L "$DIR" -name "SKILL.md" 2>/dev/null | grep -v "$SELF_SKILL" | while IFS= read -r f; do
    if head -1 "$f" | grep -q '^---'; then
      echo "frontmatter=yes path=$f"
      sed -n '2,/^---$/p' "$f" | head -10
    else
      echo "frontmatter=MISSING path=$f"
    fi
  done
done

echo "=== SKILL SYMLINK PROVENANCE ==="
for DIR in "$P/.claude/skills" "$HOME/.claude/skills"; do
  [ -d "$DIR" ] || continue
  find "$DIR" -maxdepth 1 -type l 2>/dev/null | while IFS= read -r link; do
    TARGET=$(readlink -f "$link")
    echo "link=$(basename "$link") target=$TARGET"
    if [ -d "$TARGET/.git" ]; then
      REMOTE=$(git -C "$TARGET" remote get-url origin 2>/dev/null || echo "unknown")
      COMMIT=$(git -C "$TARGET" rev-parse --short HEAD 2>/dev/null || echo "unknown")
      echo "  git_remote=$REMOTE commit=$COMMIT"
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
