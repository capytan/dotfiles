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

sub=$(command_segments "$COMMAND" | awk '
  function opt(short, long,  i, v) {
    for (i = 4; i <= NF; i++) {
      if ($i == short || $i == long) v = $(i + 1)
      else if (index($i, long "=") == 1) v = substr($i, length(long) + 2)
    }
    return v
  }
  # 引用符で始まる値に空白があると、閉じる引用符のある語まで値が続く
  function value_end(i, v,  q) {
    q = substr(v, 1, 1)
    if (q != "\"" && q != "\047") return i
    if (length(v) > 1 && substr(v, length(v)) == q) return i
    for (i++; i <= NF; i++) if (substr($i, length($i)) == q) break
    return i
  }
  # edit の対象は option でも option の値でもない最初の語。--remove-milestone だけは値を取らない
  function target(  i) {
    for (i = 4; i <= NF; i++) {
      if ($i !~ /^-/) return $i
      if ($i ~ /=/) i = value_end(i, substr($i, index($i, "=") + 1))
      else if ($i != "--remove-milestone" && ($i ~ /^--/ || length($i) == 2)) i = value_end(i + 1, $(i + 1))
    }
    return ""
  }
  /^cd[[:space:]]/ { cds = cds $0 " " }
  /^gh[[:space:]]+pr[[:space:]]+create([[:space:]]|$)/ {
    # --web と --fill は、本文を渡さなければ見直すものが無い
    if (/[[:space:]](-w|--web|-f|--fill|--fill-first|--fill-verbose)([[:space:]]|$)/ && !/[[:space:]](--body|--body-file|-b|-F|--template|-T)([[:space:]=]|$)/) next
    print cds "create", opt("-R", "--repo"), opt("-H", "--head")
  }
  /^gh[[:space:]]+pr[[:space:]]+edit([[:space:]]|$)/ && /[[:space:]](--body|--body-file|-b|-F)([[:space:]=]|$)/ { print cds "edit", target(), opt("-R", "--repo") }')
[ -n "$sub" ] || exit 0

# 直した本文での再実行も通すよう、本文を含めずに cwd・前の cd・ブランチ・サブコマンドと対象を key にする。
# 印は 30 分残るので、別の PR の本文を見直し無しに通さないよう、--repo と --head と edit の番号も key に含める
deny_once pr-body "$PWD
$(git symbolic-ref -q --short HEAD 2>/dev/null || true)
$sub" "PR の本文が必要最小限かを見直す。diff とコミットから分からないことだけを書き、変えたファイルやリソースの列挙、作業の経緯、試して捨てた案、diff の言い換え、レビューの指摘への言い訳は消す。見直したら、直した本文か同じ本文でもう一度実行する"
