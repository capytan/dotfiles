#!/bin/bash
# 使い方: bash configs/claude/hooks/test-pretooluse-pr-body.sh
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/pretooluse-pr-body.sh"
HOOK_BASH="${HOOK_BASH:-bash}"
TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/hook-test.XXXXXX")
export TMPDIR
trap 'rm -rf "$TMPDIR"' EXIT

pass=0
fail=0

check() {
  local expected=$1 cmd=$2 cwd=${3:-} out actual
  out=$("$HOOK_BASH" "$HOOK" <<<"$(jq -nc --arg c "$cmd" --arg d "$cwd" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}')")
  actual=$([ -n "$out" ] && jq -r '.hookSpecificOutput.permissionDecision' <<<"$out" || echo allow)
  if [ "$actual" = "$expected" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  expected=%-5s actual=%-5s  %s\n' "$expected" "$actual" "$cmd"
  fi
}

check deny 'gh pr create --draft --body-file body.md'
check allow 'gh pr create --draft --body "直した本文"'
# ほかの hook が止めて実行されなかった再実行も、30 分の間は止めない
check allow 'gh pr create --draft --body-file body.md'
check deny 'git fetch && gh pr edit 3 --body-file other.md'
check deny 'gh pr edit 5 --body-file other.md'
check deny 'gh pr edit 5 --body-file other.md --repo org/b'
check deny 'gh pr edit 3 --body-file a.md && gh pr edit 7 --body-file b.md'
check allow 'gh pr edit 3 --title "x"'
check allow 'gh pr view 3'
check allow 'git commit -m "add gh pr create hook"'

# 別の repo や head の PR は、それぞれ 1 回止める
check deny 'cd ../a && gh pr create --body-file body.md'
check deny 'cd ../b && gh pr create --body-file body.md'
check deny 'gh pr create --head feat-a --body-file body.md'
check deny 'gh pr create -H feat-b --body-file body.md'
check deny 'gh pr create --draft --body-file body.md' "$TMPDIR"

# option の後ろの番号も edit の対象として読む
check deny 'gh pr edit --body-file a.md 21'
check deny 'gh pr edit --body-file a.md 22'
check deny 'gh pr edit --title "a b" --body-file a.md 23'
check deny 'gh pr edit --title "a b" --body-file a.md 24'

# 本文を渡さない create は止めない
check allow 'gh pr create --web --head feat-c'
check allow 'gh pr create --fill --head feat-d'
check allow 'gh pr create -f -H feat-e'
check deny 'gh pr create --fill --body "x" --head feat-f'

# 本文の option を見つけにくい書き方でも止める
nl=$'\n'
# 本文だけが違う形は同じ key になるので、case ごとに --head を変える
check deny "gh pr create --fill -H t1 \\${nl}  --body-file c.md"
check deny "gh pr create --web -H t2 --title x \\${nl}  --body 'text'"
check deny 'gh pr create --fill -H t3 -Fc.md'
check deny 'gh pr create --fill -H t4 --title "a & b" --body-file d.md'
check deny "gh pr create -H t5 --title 'fix --fill parsing' \\${nl}  --body-file e.md"
check deny "gh pr create --fill -H t6 -b'text'"
check deny 'gh pr create --fill -H t7 -Tt.md'
check deny "gh pr edit 31 \\${nl}  --body-file a.md"

# 対象が違えば、書き方によらず 2 つ目も止める
for opt in --head --repo; do
  check deny "gh pr create --draft \\${nl}  $opt o/a \\${nl}  --body-file f.md"
  check deny "gh pr create --draft \\${nl}  $opt o/b \\${nl}  --body-file f.md"
done
check deny 'gh pr create -Hfa --body-file g.md'
check deny 'gh pr create -Hfb --body-file g.md'
check deny 'gh pr create -H fc --body "use --head example here"'
check deny 'gh pr create -H fd --body "use --head example here"'
check deny "gh pr edit --body 'l1${nl}l2' 41"
check deny "gh pr edit --body 'l1${nl}l2' 42"

# 本文だけを直した再実行は通す
check deny 'gh pr create -H fe --body "uses --head foo"'
check allow 'gh pr create -H fe --body "shorter"'

# heredoc の中の引用符で、後ろの対象が読み飛ばされない
check deny "cat >b.md <<'EOF'${nl}don't${nl}EOF${nl}gh pr create -H ff --body-file b.md"
check deny "cat >b.md <<'EOF'${nl}don't${nl}EOF${nl}gh pr create -H fg --body-file b.md"

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
