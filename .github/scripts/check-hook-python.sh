#!/usr/bin/env bash
# hook は開いたプロジェクトを cwd にして動くので、-I の無い python はプロジェクトの json.py などを実行する。
# / への移動と、python の語が無い起動（変数に入れた "$PY" など）と、./python3 -I のようなプロジェクトの中の python は検査しない。
# 2 行目以降の #! の行（heredoc で書き出すスクリプトの shebang）もコメントとして除く。
# 使い方: repo の root で bash .github/scripts/check-hook-python.sh
set -euo pipefail
# UTF-8 の locale では、不正なバイトより後ろが照合に一致しない
export LC_ALL=C

# herdr-agent-state.sh は herdr が生成するので編集せず、下で呼び出し側の cd / と PYTHONPATH= を確かめる
paths=(configs/claude/hooks ':!configs/claude/hooks/test-*' ':!configs/claude/hooks/herdr-agent-state.sh')
word='(^|[^[:alnum:]_])python[0-9]*([^[:alnum:]_]|$)'

files=$(git ls-files -- "${paths[@]}")
[ -n "$files" ] || { echo "検査する hook が無い" >&2; exit 1; }
# 下の照合は path に : が無い前提
case $files in *:*) echo "hook のファイル名に : を使わない" >&2; exit 1 ;; esac
# git grep は symlink の先を読まない
modes=$(git ls-files -s -- "${paths[@]}")
case $'\n'$modes in *$'\n120000 '*) echo "hook に symlink を置かない" >&2; exit 1 ;; esac

# git grep の 1 は一致なし
rc=0
lines=$(git grep -naE "$word" -- "${paths[@]}") || rc=$?
[ "$rc" -le 1 ] || exit "$rc"

commands=$(jq -r '.hooks[]?[]?.hooks[]? | [.command, .args[]?] | join(" ") | split("\n")[]
  | "configs/claude/settings.json:0:" + .' configs/claude/settings.json)

# コメントの行（1 行目の shebang は残す）と、許す書き方の部分を除いて python が残る行は失敗にする。
# 先頭の path:行番号: は照合しない
bad=$(printf '%s\n' "$lines" "$commands" |
  sed -E -e '/^[^:]+:1:#!/!{/^[^:]+:[0-9]+:[[:space:]]*#/d;}' \
    -e 's/python3 -I |command -v python3 >\/dev\/null//g' \
    -e 's/reason="\$reason python3 - や ssh など//' |
  { grep -E "^[^:]+:[0-9]+:(.*[^[:alnum:]_])?python[0-9]*([^[:alnum:]_]|$)" || [ $? -eq 1 ]; })
if [ -n "$bad" ]; then
  printf 'hook の python は python3 -I で起動する:\n%s\n' "$bad" >&2
  exit 1
fi

# herdr の再インストールは cd / の無い entry を足すので、commit した PR で検出する
jq -e '[.hooks[]?[]?.hooks[]? | select(tostring | contains("herdr-agent-state.sh"))]
  | all(.command | startswith("cd / && PYTHONPATH= "))' \
  configs/claude/settings.json >/dev/null || {
  echo 'settings.json の herdr-agent-state.sh の command は "cd / && PYTHONPATH= " で始める' >&2
  exit 1
}
