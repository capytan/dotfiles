#!/usr/bin/env bash
# テストはここで走らせない。worktree のテストスクリプトを sandbox の外で実行すると、sandbox の中で書き換えたコードが承認なしに動く
set -uo pipefail

INPUT=$(cat)
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
cd "$ROOT" || exit 0

paths=(configs/claude/hooks configs/claude/settings.json)
# origin/main が無いときは HEAD と比べる
base=$(git merge-base HEAD origin/main 2>/dev/null || echo HEAD)
changes=$(
  git diff "$base" -- "${paths[@]}"
  git ls-files --others --exclude-standard -- "${paths[@]}" | while IFS= read -r f; do
    printf '%s\n' "$f"
    cat "$f"
  done
)
[ -n "$changes" ] || exit 0

# 同じ変更で 2 回目の Stop は通す。変更が変わるとまた止める
sig=$(printf '%s' "$changes" | cksum | cut -d' ' -f1)
session=$(jq -r '.session_id // "none"' <<<"$INPUT" | tr -c 'A-Za-z0-9_-' '_')
state_dir="${TMPDIR:-/tmp}/dotfiles-stop-hook"
mkdir -p "$state_dir"
state="$state_dir/$session"
[ -f "$state" ] && [ "$(cat "$state")" = "$sig" ] && exit 0
printf '%s\n' "$sig" >"$state"

echo "configs/claude/hooks か settings.json を変えています。次の 3 つを Bash ツールで実行し、結果を確認してから終わってください。" >&2
echo "bash configs/claude/hooks/test-pretooluse-validate-command.sh" >&2
echo "bash configs/claude/hooks/test-pretooluse-pr-body.sh" >&2
echo "bash configs/claude/hooks/test-pretooluse-added-comments.sh" >&2
exit 2
