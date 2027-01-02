#!/usr/bin/env bash
# 使い方: bash .github/scripts/test-check-hook-python.sh
set -uo pipefail

check="$(cd "$(dirname "$0")" && pwd)/check-hook-python.sh"
# git hook などから呼ばれても、呼び出し元の repo を操作しない
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
tmp=$(mktemp -d "${TMPDIR:-/tmp}/check-hook-test.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
cd "$tmp" || exit 1
git init -q || exit 1
hooks=configs/claude/hooks
mkdir -p "$hooks"
herdr='cd / && PYTHONPATH= bash ~/.claude/hooks/herdr-agent-state.sh session'

settings() {
  jq -n '{hooks: {SessionStart: [{hooks: [$ARGS.positional[] | {type: "command", command: .}]}]}}' \
    --args "$@" >configs/claude/settings.json
}

fail=0
expect() {
  local want=$1 label=$2 rc
  git add -A
  bash "$check" >/dev/null 2>&1
  rc=$?
  [ "$rc" -eq "$want" ] || {
    echo "FAIL $label: rc=$rc"
    fail=1
  }
}

settings "$herdr"
printf '#!/bin/bash\n# python3 を使う\ncommand -v python3 >/dev/null || exit 0\npython3 -I - </dev/null\n' >"$hooks/run-python.sh"
expect 0 '正しい書き方'

echo '#!/usr/bin/env python3' >"$hooks/x.sh"
expect 1 'shebang'
# NUL があると git grep は -a なしで行を出さない
printf '"$(command -v python3)" - # \0\n' >"$hooks/x.sh"
expect 1 'command -v の結果を実行'
rm "$hooks/x.sh"

echo "python3 -c 'import json'" >"$hooks/a:b.sh"
expect 1 'ファイル名に :'
rm "$hooks/a:b.sh"

settings "$herdr" 'python3 -c "import json"'
expect 1 'settings.json の command'

settings 'cd / && bash ~/.claude/hooks/herdr-agent-state.sh session'
expect 1 'PYTHONPATH= の無い herdr の command'

[ "$fail" -eq 0 ] && echo ok
exit "$fail"
