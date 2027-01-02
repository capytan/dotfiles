#!/bin/bash
# PreToolUse hook: 本文を渡す gh pr create / gh pr edit を 1 回止め、本文を必要最小限に見直させる
# 行数で弾くと要る説明まで削られるので、上限は設けない
set -euo pipefail

INPUT=$(cat)
# Bash のたびに動くので、対象外は fork せずに抜ける
case $INPUT in *gh*pr*) ;; *) exit 0 ;; esac
. "$(dirname "$0")/lib-hook-common.sh"
[ "$(jq -r '.tool_name // empty' <<<"$INPUT")" = "Bash" ] || exit 0
COMMAND=$(jq -r '.tool_input.command // empty' <<<"$INPUT")
CWD=$(jq -r '.cwd // empty' <<<"$INPUT")
[ -n "$CWD" ] && [ -d "$CWD" ] && cd "$CWD"

# \ の改行をつないでから、対象のコマンドかを見る
bs_nl=$'\\\n'
joined=${COMMAND//"$bs_nl"/}
# 引用符の中の区切りでは分けず、$( ) の中身は別の segment にする。
# heredoc、$'…'、(# と )# (コメントか glob か決められない)、閉じない引用は読めないので、呼び出し側が command_segments に戻す
split_quoted() {
  CMD=$1 LC_ALL=C awk '
  function add(c) { buf[d] = buf[d] c }
  function text(c) { add(c ~ /[;&|\n]/ ? "_" : c) }
  BEGIN {
    s = ENVIRON["CMD"]; n = length(s); d = 0
    for (i = 1; i <= n; i++) {
      c = substr(s, i, 1); x = substr(s, i + 1, 1)
      if (q[d] == "\047") { if (c == q[d]) q[d] = ""; text(c); continue }
      if (c == "\\") { add(c); text(x); i++; esc = i; continue }
      if (c == "$" && x == "(") { add("$_"); d++; buf[d] = ""; i++; continue }
      if (q[d] != "") { if (c == q[d]) q[d] = ""; text(c); continue }
      if (c == "<" && x == "<") exit 1
      if (c == "$" && x == "\047") exit 1
      if (c == "#" && i > 1 && substr(s, i - 1, 1) ~ /[()]/ && i - 1 != esc) exit 1
      if (c == "#" && (i == 1 || (i - 1 != esc && substr(s, i - 1, 1) ~ /[[:space:];&|]/))) {
        while (i < n && substr(s, i + 1, 1) != "\n") i++
        continue
      }
      if (c == "\"" || c == "\047") q[d] = c
      if (c == "(") p[d]++
      if (c == ")") {
        if (p[d] > 0) p[d]--
        else if (d > 0) { print buf[d]; d--; continue }
      }
      if (c ~ /[;&|\n]/) { print buf[d]; buf[d] = ""; continue }
      add(c)
    }
    if (d > 0 || q[0] != "") exit 1
    print buf[0]
  }'
}

# 判定は 2 つの OR。1 つ目は区切り文字でそのまま分け、gh pr で始まる segment を見る。
# 引用の中の文も止めるが、分け方を読み違えても、この形は通らない
plain=$(command_segments "$joined")
body_re='(^|[[:space:]])(--body|--body-file|-[a-zA-Z]*[bF])'
create=0 edit=0
grep -qE '^gh[[:space:]]+pr[[:space:]]+create([[:space:]]|$)' <<<"$plain" && create=1
# 本文の option は引用符の中の区切りの後ろにも来るので、segment でなくコマンド全体から探す
grep -qE '^gh[[:space:]]+pr[[:space:]]+edit([[:space:]]|$)' <<<"$plain" &&
  grep -qE "$body_re" <<<"$joined" && edit=1

# 2 つ目は引用と $( ) を読み、前に置ける語を外し、-R / --repo や引用した語も受け付ける。
# 引用符を先に消すと、値に空白のある代入を外せない
part_re=$'\\$\\([^()]*\\)|"[^"]*"|\'[^\']*\'|[^[:space:]"\'()]'
prefix_re="^((if|then|elif|else|while|until|do|time|env|command|exec|nohup|!)[[:space:]]+|[A-Za-z_][A-Za-z0-9_]*=($part_re)*[[:space:]]+|([A-Za-z_][A-Za-z0-9_]*=)?\"?\\\$\\([[:space:]]*)"
split=$(split_quoted "$joined") || split=$plain
segments=$(sed -E -e 's/^[[:space:]({]+//' -e ':a' -e "s#$prefix_re##" -e 'ta' -e "s#[\"']##g" <<<"$split")
# -R / --repo は pr の前にも後ろにも書ける
repo_flags='([[:space:]]+(-R[[:space:]]*|--repo([[:space:]]+|=))(\$\([^()]*\)|`[^`]*`|[^[:space:]])+)*'
gh_pr="^gh${repo_flags}[[:space:]]+pr${repo_flags}[[:space:]]+"
end='([[:space:]<>)]|$)'
grep -qE "${gh_pr}(create|new)$end" <<<"$segments" && create=1
if grep -qE "${gh_pr}edit$end" <<<"$segments"; then
  # -Rgithub/x の b を -b と読まないよう、repo の指定を除いて探す。引用した option は長い形だけを見る
  rest=$(sed -E 's#(^|[[:space:]])-R[^[:space:]]*#\1#g' <<<"$joined")
  grep -qE "$body_re|(^|[[:space:]])[\"'](--body|--body-file)[\"'=]" <<<"$rest" && edit=1
fi
[ "$create$edit" != 00 ] || exit 0

# create を見直し無しに通すのは、本文を渡さないと確かめられる形だけ。
# 1 行で、引用符も区切りも無く、option がすべて下の一覧にあり、--web か --fill がある
safe='[ =][A-Za-z0-9_./@:,][A-Za-z0-9_./@:,-]*'
no_body="^([A-Za-z_][A-Za-z0-9_]*=[A-Za-z0-9_./:-]* )*gh( (-R|--repo)$safe)* pr( (-R|--repo)$safe)* (create|new)( (-w|--web|-f|--fill|--fill-first|--fill-verbose|-d|--draft|(-B|--base|-H|--head|-R|--repo|-a|--assignee|-l|--label|-r|--reviewer)$safe))*\$"
fill='[[:space:]](-w|--web|-f|--fill|--fill-first|--fill-verbose)([[:space:]]|$)'
bare=$COMMAND
[[ $bare =~ ^([A-Za-z_][A-Za-z0-9_]*=)?\$\((.*)\)$ ]] && bare=${BASH_REMATCH[2]}
if [ "$edit" = 0 ] && [[ $bare =~ $no_body ]] && [[ $bare =~ $fill ]]; then exit 0; fi

# key はコマンドから gh pr の本文と title を除いたもの。直した本文での再実行は通り、対象が変われば止まる。
# 引用符が閉じない、heredoc、$( ) のように語に分けられない形は、コマンド全体を key にする
target=$(CMD=$COMMAND awk '
  function keep() { out = out w "\n"; w = ""; has = 0 }
  function emit() {
    if (!has) return
    # gh と pr の間の repo の指定と、gh の前の代入などは語数に数えず、key には残す
    if (start == 1 && (repo_arg || w ~ /^(-R|--repo)/)) { repo_arg = (w == "-R" || w == "--repo"); keep(); return }
    if (start == 0 && w ~ /^([A-Za-z_][A-Za-z0-9_]*=.*|if|then|elif|else|while|until|do|time|env|command|exec|nohup|!)$/) { keep(); return }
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
      if (c ~ /[;&|\n]/) { emit(); out = out ";\n"; start = 0; gh = 0; skip = 0; repo_arg = 0; continue }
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
