#!/usr/bin/env bash
# hook は開いたプロジェクトを cwd にして動くので、-I の無い python はプロジェクトの json.py などを実行する。
# 使い方: repo の root で bash .github/scripts/check-hook-python.sh
set -euo pipefail

# herdr-agent-state.sh は herdr が生成するので編集せず、下で呼び出し側の cd / を確かめる
paths=(configs/claude/hooks ':!configs/claude/hooks/test-*' ':!configs/claude/hooks/herdr-agent-state.sh')
word='(^|[^[:alnum:]_])python[0-9]*([^[:alnum:]_]|$)'

files=$(git ls-files -- "${paths[@]}")
[ -n "$files" ] || { echo "検査する hook が無い" >&2; exit 1; }

# git grep の 1 は一致なし
rc=0
lines=$(git grep -nE "$word" -- "${paths[@]}") || rc=$?
[ "$rc" -le 1 ] || exit "$rc"

# コメントの行と、許す書き方の部分を除いて python が残る行は失敗にする
bad=$(printf '%s\n' "$lines" |
  sed -E -e '/^[^:]+:[0-9]+:[[:space:]]*#/d' \
    -e 's/python3 -I |command -v python3//g' \
    -e 's/reason="\$reason python3 - や ssh など//' |
  { grep -E "$word" || [ $? -eq 1 ]; })
if [ -n "$bad" ]; then
  printf 'hook の python は python3 -I で起動する:\n%s\n' "$bad" >&2
  exit 1
fi

# herdr の再インストールは cd / の無い entry を足すので、commit の前に検出する
jq -e '[.. | .command? | strings | select(contains("herdr-agent-state.sh"))] | all(startswith("cd / && "))' \
  configs/claude/settings.json >/dev/null || {
  echo 'settings.json の herdr-agent-state.sh の command は "cd / && " で始める' >&2
  exit 1
}
