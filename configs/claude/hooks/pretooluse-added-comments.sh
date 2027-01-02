#!/bin/bash
# PreToolUse hook: まだ見せていない足したコードのコメントがある gh pr create を止め、コメントを一覧にして見直させる
set -euo pipefail

# partial clone で足りない object を取りに行くと、対象の repo の設定にあるプログラムが起動する
export GIT_NO_LAZY_FETCH=1

INPUT=$(cat)
# Bash のたびに動くので、対象外は fork せずに抜ける
case $INPUT in *'gh '*pr*create* | *'gh '*pr*new*) ;; *) exit 0 ;; esac
. "$(dirname "$0")/lib-hook-common.sh"
[ "$(jq -r '.tool_name // empty' <<<"$INPUT")" = "Bash" ] || exit 0
COMMAND=$(jq -r '.tool_input.command // empty' <<<"$INPUT")
CWD=$(jq -r '.cwd // empty' <<<"$INPUT")
[ -n "$CWD" ] && [ -d "$CWD" ] && cd "$CWD"

# 引用符の中の空白を含めて 1 語を読むための、語の部品
part_re='"[^"]*"|'\''[^'\'']*'\''|\\.|[^[:space:]"'\''\\)]+'
# 行末まで一致しない cd は、移動先が分からないものとして扱う
tail_re='[[:space:]]*([0-9]*[<>][^)]*|#.*)?$'
cd_re="^(cd|pushd)(([[:space:]]+(-[LP]+|--))*)[[:space:]]+(($part_re)+)$tail_re"
popd_re="^popd$tail_re"
assign_re="^[A-Za-z_][A-Za-z0-9_]*=($part_re)*[[:space:]]+"
repo_flags='([[:space:]]+(-R|--repo)[[:space:]]*[^[:space:]]+)*'
create_re="^gh${repo_flags}[[:space:]]+pr${repo_flags}[[:space:]]+(create|new)([[:space:]]|$)"

# unquote <word>: シェルが cd に渡すパスを to に入れる。展開するのは $HOME と先頭の ~ だけ
unquote() {
  local rest=$1 part
  to=
  case $rest in '~' | '~/'*) to=$HOME rest=${rest#\~} ;; esac
  while [[ $rest =~ ^($part_re) ]]; do
    part=${BASH_REMATCH[1]}
    rest=${rest:${#part}}
    case $part in
      \'*) part=${part:1:${#part}-2} ;;
      \\*) part=${part:1} ;;
      *)
        part=${part#\"}
        part=${part%\"}
        part=${part//\$\{HOME\}/$HOME}
        part=${part//\$HOME/$HOME}
        ;;
    esac
    to+=$part
  done
}

# follow <segment>: cd / pushd / popd を dir と unknown に反映する。追えるのは入れ子でない pushd と popd まで。
# cdir は cd だけを追った場所で、移動先が分からないときはここを調べる
follow() {
  local seg=$1 link=-L next
  if [[ $seg == popd* ]]; then
    if [[ $seg =~ $popd_re && -n $saved && -z $nested ]]; then
      dir=$saved unknown=$saved_unknown saved=
    else
      unknown=$seg
    fi
    return 0
  fi
  if [[ $seg == pushd* ]]; then
    [[ -n $saved ]] && nested=1
    saved=$dir saved_unknown=$unknown
  fi
  if ! [[ $seg =~ $cd_re ]]; then
    unknown=$seg
    [[ $seg == pushd* ]] && nested=1
    return 0
  fi
  [[ ${BASH_REMATCH[2]} == *P* ]] && link=-P
  unquote "${BASH_REMATCH[5]}"
  # - は直前の場所で、この hook からは分からない
  if [[ $to == - ]]; then
    unknown=$seg
    return 0
  fi
  if [[ $seg == cd* ]] && next=$(cd "$cdir" && cd "$link" -- "$to" >/dev/null 2>&1 && pwd); then
    cdir=$next
  fi
  # 分からない場所からの相対パスは、分からないままにする
  [[ -n $unknown && $to != /* ]] && return 0
  if next=$(cd "$dir" && cd "$link" -- "$to" >/dev/null 2>&1 && pwd); then
    dir=$next unknown=
  else
    unknown=$seg
  fi
}

# 対象の repo を、前の移動から決める
found=0 dir=$PWD cdir=$PWD unknown= saved= saved_unknown= nested= paren= moved=
# bash 3.2 は長い文字列の ${var//} が遅く hook の timeout を超えるので、行の継続と括弧は外部コマンドで処理する
parens() { local only; only=$(tr -cd "$1" <<<"$2"); echo "${#only}"; }
while IFS= read -r seg; do
  lead=
  [[ $seg =~ ^[[:space:]\(\{]+ ]] && lead=${BASH_REMATCH[0]}
  [[ -z $paren && $lead == *\(* ]] && (($(parens '(' "$seg") > $(parens ')' "$seg"))) && paren=1
  whole=$seg
  seg=${seg:${#lead}}
  while [[ $seg =~ $assign_re ]]; do seg=${seg:${#BASH_REMATCH[0]}}; done
  if [[ $seg =~ $create_re ]]; then
    found=1
    break
  fi
  if [[ $seg =~ ^(cd|pushd|popd)([[:space:]\)\<\>]|$) ]]; then
    [[ -n $paren ]] && moved=1
    follow "$seg"
  fi
  # サブシェルの中の移動は、閉じると戻る
  [[ -n $moved && $whole == *\)* ]] && (($(parens ')' "$whole") > $(parens '(' "$whole"))) && unknown=$seg
done < <(printf '%s\n' "$COMMAND" | awk '{ if (sub(/\\$/, "")) { printf "%s", $0; j = 1 } else { print; j = 0 } } END { if (j) print "" }' | tr ';&|' '\n\n\n')
[ "$found" = 1 ] || exit 0
[ -z "$unknown" ] || dir=$cdir

unknown_key() {
  printf '%s\n%s\n%s' "$dir" "$(git -C "$dir" symbolic-ref -q --short HEAD 2>/dev/null || true)" "$unknown"
}
# 調べた場所に出すコメントが無くても、移動先が分からなければ 1 回は止める
stop_unknown() {
  [ -z "$unknown" ] || deny_once added-comments-nodir "$(unknown_key)" \
    "対象の repo が分からないので、足したコメントを一覧にできない。自分で差分のコメントを見直してから、もう一度実行する"
}

# 下の pathspec の . は cwd からの相対なので、worktree の先頭で調べる
if ! root=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null); then
  # .git の中など、repo の中でも作業ツリーが無い場所
  if git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
    deny_once added-comments-notree "$dir
$(git -C "$dir" symbolic-ref -q --short HEAD 2>/dev/null || true)" "作業ツリーの外なので、足したコメントを一覧にできない。自分で差分のコメントを見直してから、もう一度実行する"
  else
    stop_unknown
  fi
  exit 0
fi
cd "$root"

# 後の commit で消したコメントを出さないよう正味の差分を見る。rebase の後に main 側の変更を拾わないよう、
# 起点は main との merge-base にする
default=$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || echo origin/main)
base=$(git merge-base "$default" HEAD 2>/dev/null || true)
[ -n "$base" ] || { stop_unknown; exit 0; }

# 見せたコメントを 30 分覚え、まだ見せていないものがあるときだけ止める。HEAD を key にすると、
# 見直して commit するたびに同じコメントでまた止まり、ほかの hook と交互に止め続ける。
# 行番号は前の行を消すとずれるので、ファイルと本文と、同じ本文の何個目かで覚える
marker added-comments "$PWD
$(git symbolic-ref -q --short HEAD || true)" || : >"$MARKER"
seen=$MARKER
# 追記のたびに期限が延びると、最初に見せたコメントがいつまでも見直し済みのままになるので、
# 期限は最初に見せた時から数える
touch -r "$seen" "$seen.stamp"

# Markdown などの見出しと箇条書きはコメントではないので外す。
# git diff は diff.submodule などの設定で submodule の中の git diff を起動し、下のオプションが渡らないので diff-tree を使う
if ! diff=$(git diff-tree -p -M --no-ext-diff --no-textconv --no-color -U0 "$base" HEAD -- . ':(exclude)*.md' ':(exclude)*.mdx' ':(exclude)*.txt' ':(exclude)*.rst'); then
  deny_once added-comments-nodiff "$PWD
$(git symbolic-ref -q --short HEAD || true)" "差分を取れないので、足したコメントを一覧にできない。自分で差分のコメントを見直してから、もう一度実行する"
  exit 0
fi
comments=$(awk -v seen="$seen" '
  BEGIN { while ((getline l < seen) > 0) shown[l] }
  /^\+\+\+ / { file = substr($0, 7); next }
  /^@@/ { split($3, a, ","); line = substr(a[1], 2) + 0; next }
  /^\+/ {
    text = substr($0, 2)
    # C 系の行頭の # は preprocessor の指示
    if (text ~ /^[[:space:]]*(#|\/\/|\/\*|\*[[:space:]]|--[[:space:]]|<!--)/ && text !~ /^#!/ &&
        !(file ~ /\.(c|h|cc|cpp|cxx|hh|hpp|hxx|m|mm|cs)$/ && text ~ /^[[:space:]]*#/)) {
      sub(/^[[:space:]]+/, "", text)
      key = file "\t" text "\t" ++count[file "\t" text]
      # 出せなかった分は覚えず、次の回に出す
      if (!(key in shown) && n++ < 40) {
        print key >>seen
        printf "%s:%d: %s\n", file, line, text
      }
    }
    line++
  }' <<<"$diff")
touch -r "$seen.stamp" "$seen"
[ -n "$comments" ] || { stop_unknown; exit 0; }

note=
if [ -n "$unknown" ]; then
  # 一覧で止めた分は、同じコマンドをもう一度止めない
  marker added-comments-nodir "$(unknown_key)" || : >"$MARKER"
  note="対象の repo が分からないので、$PWD のコメントを出す。移動先が別の repo なら、そちらの差分は自分で見直す
"
fi
deny "${note}足したコメントが必要最小限かを見直す。コードから読めない理由・制約・前提だけを残し、処理の説明、名前の言い換え、経緯、Issue への誘導は消す。直したら commit して push してから、このままでよければそのまま、もう一度実行する
$comments"
