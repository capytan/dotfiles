#!/usr/bin/env bash
# 使い方: tip-status.sh <owner/repo> <今の sha> <候補の sha>
# 今の commit から見た候補の位置を 1 行で出す。zeno.zsh と script の gh の拡張で同じ判定にするため。
# compare API を使うので、拡張のディレクトリに fetch しなくて済む。判定できなければ失敗する。
set -euo pipefail

[ "$2" != "$3" ] || { echo "候補なし"; exit 0; }
s=$(gh api "repos/$1/compare/$2...$3" --jq .status)
case "$s" in
  identical) echo "候補なし" ;;
  ahead) echo "候補あり" ;;
  behind) echo "基準が 168 時間未満" ;;
  diverged) echo "別の系統（force push の疑い。止めて報告）" ;;
  *) echo "compare の status を読めない: $s" >&2; exit 1 ;;
esac
