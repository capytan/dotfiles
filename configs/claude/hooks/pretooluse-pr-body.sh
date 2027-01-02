#!/bin/bash
# PreToolUse hook: 本文を渡す gh pr create / gh pr edit を 1 回止め、本文を必要最小限に見直させる
# 行数で弾くと要る説明まで削られるので、上限は設けない
set -euo pipefail

INPUT=$(cat)
# Bash のたびに動くので、対象外は fork せずに抜ける
case $INPUT in *'gh pr'*) ;; *) exit 0 ;; esac
. "$(dirname "$0")/lib-hook-common.sh"
[ "$(jq -r '.tool_name // empty' <<<"$INPUT")" = "Bash" ] || exit 0
COMMAND=$(jq -r '.tool_input.command // empty' <<<"$INPUT")
CWD=$(jq -r '.cwd // empty' <<<"$INPUT")
[ -n "$CWD" ] && [ -d "$CWD" ] && cd "$CWD"

# \ の改行をつないでから、対象のコマンドかを見る
bs_nl=$'\\\n'
joined=${COMMAND//"$bs_nl"/}
segments=$(command_segments "$joined")
create=0 edit=0
grep -qE '^gh[[:space:]]+pr[[:space:]]+create([[:space:]]|$)' <<<"$segments" && create=1
# 本文の option は引用符の中の区切りの後ろにも来るので、segment でなくコマンド全体から探す
grep -qE '^gh[[:space:]]+pr[[:space:]]+edit([[:space:]]|$)' <<<"$segments" &&
  grep -qE '(^|[[:space:]])(--body|--body-file|-[a-zA-Z]*[bF])' <<<"$joined" && edit=1
[ "$create$edit" != 00 ] || exit 0

# create を見直し無しに通すのは、本文を渡さないと確かめられる形だけ。
# 1 行で、引用符も区切りも無く、option がすべて下の一覧にあり、--web か --fill がある
no_body='^gh pr create( (-w|--web|-f|--fill|--fill-first|--fill-verbose|-d|--draft|(-B|--base|-H|--head|-R|--repo|-a|--assignee|-l|--label|-r|--reviewer)[ =][A-Za-z0-9_./@:,][A-Za-z0-9_./@:,-]*))*$'
fill='[[:space:]](-w|--web|-f|--fill|--fill-first|--fill-verbose)([[:space:]]|$)'
if [ "$edit" = 0 ] && [[ $COMMAND =~ $no_body ]] && [[ $COMMAND =~ $fill ]]; then exit 0; fi

# key はコマンドから gh pr の本文と title を除いたもの。直した本文での再実行は通り、対象が変われば止まる。
# 引用符が閉じない、heredoc、$( ) のように語に分けられない形は、コマンド全体を key にする
target=$(CMD=$COMMAND awk '
  function emit() {
    if (!has) return
    if (start == 0) first = w
    else if (start == 1) gh = (first == "gh" && w == "pr")
    start++
    if (skip) skip = 0
    else if (gh && w ~ /^(--body|--body-file|--title|-b|-F|-t)$/) skip = 1
    else if (!(gh && w ~ /^(--(body|body-file|title)=|-[bFt].)/)) out = out w "\n"
    w = ""; has = 0
  }
  BEGIN {
    s = ENVIRON["CMD"]; n = length(s)
    for (i = 1; i <= n; i++) {
      c = substr(s, i, 1); d = substr(s, i + 1, 1)
      if (q == "\047") { if (c == q) q = ""; else w = w c; continue }
      if (c == "\\") { i++; if (d != "\n") { w = w d; has = 1 }; continue }
      if (c == "`" || (c == "$" && d == "(")) exit 1
      if (q != "") { if (c == q) q = ""; else w = w c; continue }
      if (c == "\"" || c == "\047") { q = c; has = 1; continue }
      if (c == "<" && d == "<") exit 1
      if (c == " " || c == "\t") { emit(); continue }
      if (c ~ /[;&|\n]/) { emit(); out = out ";\n"; start = 0; gh = 0; skip = 0; continue }
      w = w c; has = 1
    }
    emit()
    if (q != "") exit 1
    printf "%s", out
  }') || target=$COMMAND

# 印は 30 分残るので、cwd とブランチも key に含める
deny_once pr-body "$PWD
$(git symbolic-ref -q --short HEAD 2>/dev/null || true)
$target" "PR の本文が必要最小限かを見直す。diff とコミットから分からないことだけを書き、変えたファイルやリソースの列挙、作業の経緯、試して捨てた案、diff の言い換え、レビューの指摘への言い訳は消す。見直したら、直した本文か同じ本文でもう一度実行する。本文を heredoc やコマンド置換で渡すと、直した後の実行もまた止まるので、ファイルに書いて --body-file で渡す"
