#!/usr/bin/env bash
set -uo pipefail

MAX_REPEAT=3
INPUT=$(cat)
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
cd "$ROOT" || exit 0

[ "$(jq -r '.stop_hook_active // false' <<<"$INPUT")" = "true" ] && exit 0

# origin/main が無いときは走らせる側に倒す
if base=$(git merge-base HEAD origin/main 2>/dev/null); then
  [ -n "$(git diff --name-only "$base" -- configs/claude/hooks configs/claude/settings.json)" ] || exit 0
fi

# テストは文字列を hook に渡すだけで、実ファイルを読まない。環境変数は PATH と HOME だけ渡し、トークン類を持ち込まない。
# HOME は mise の shim が設定を読むのに要る
work=$(mktemp -d) || exit 0
out="$work/out.txt"
status=0
for t in test-pretooluse-validate-command.sh test-pretooluse-pr-body.sh test-pretooluse-added-comments.sh; do
  env -i PATH="$PATH" HOME="$HOME" TMPDIR="$work" bash "configs/claude/hooks/$t" >>"$out" 2>&1 || status=1
done
[ "$status" -eq 0 ] && exit 0

session=$(jq -r '.session_id // "none"' <<<"$INPUT" | tr -c 'A-Za-z0-9_-' '_')
state_dir="${TMPDIR:-/tmp}/dotfiles-stop-hook"
mkdir -p "$state_dir"
state="$state_dir/$session"
sig=$(grep -E 'FAIL|fail' "$out" | cksum | cut -d' ' -f1)
prev_sig="" count=0
[ -f "$state" ] && read -r prev_sig count <"$state"
if [ "$prev_sig" = "$sig" ]; then count=$((count + 1)); else count=1; fi
printf '%s %s\n' "$sig" "$count" >"$state"

if [ "$count" -ge "$MAX_REPEAT" ]; then
  echo "hook のテストが同じ失敗で ${MAX_REPEAT} 回落ちたため、止めるのをやめます。失敗は残っています。" >&2
  tail -n 20 "$out" >&2
  exit 0
fi

echo "configs/claude/hooks のテストが失敗しました (${count}/${MAX_REPEAT} 回目)。直してから終わってください。" >&2
tail -n 40 "$out" >&2
exit 2
