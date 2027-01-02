#!/bin/bash
# 使い方: bash configs/claude/hooks/test-worktree-git-wt.sh
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/worktree-git-wt.sh"
HOOK_BASH=$(command -v "${HOOK_BASH:-bash}")
TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/hook-test.XXXXXX")
export TMPDIR
trap 'rm -rf "$TMPDIR"' EXIT

# 引数を記録するだけで何も出力しない git-wt
mkdir "$TMPDIR/bin"
printf '#!/bin/sh\necho "$*" >>"%s/called"\n' "$TMPDIR" >"$TMPDIR/bin/git-wt"
chmod +x "$TMPDIR/bin/git-wt"

pass=0
fail=0

# check <PATH> <json> <stderr に出る理由>
check() {
  local err status
  err=$(PATH=$1 "$HOOK_BASH" "$HOOK" <<<"$2" 2>&1 >/dev/null)
  status=$?
  if [ "$status" -ne 0 ] && [[ $err == *"$3"* ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  status=%s stderr=%s  %s\n' "$status" "$err" "$2"
  fi
}

check /usr/bin:/bin '{"hook_event_name":"WorktreeCreate","name":"x"}' 'git-wt is not installed'
check "$TMPDIR/bin:$PATH" '{"hook_event_name":"WorktreeCreate","name":"x"}' 'no worktree path'
rm -f "$TMPDIR/called"
check "$TMPDIR/bin:$PATH" '{"hook_event_name":"WorktreeRemove","cwd":"/x"}' 'worktree_path is empty'
if [ -e "$TMPDIR/called" ]; then
  fail=$((fail + 1))
  echo 'FAIL  git wt called without worktree_path'
fi

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
