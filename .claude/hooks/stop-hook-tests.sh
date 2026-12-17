#!/usr/bin/env bash
# テストはここで走らせない。worktree のテストスクリプトを sandbox の外で実行すると、sandbox の中で書き換えたコードが承認なしに動く
set -uo pipefail

# .git/config は sandbox の中から書けるので、git が設定のコマンドを実行しないようにする
GIT=(git -c core.fsmonitor=)

INPUT=$(cat)
ROOT=$("${GIT[@]}" rev-parse --show-toplevel 2>/dev/null) || exit 0
cd "$ROOT" || exit 0

paths=(configs/claude/hooks configs/claude/settings.json)
if base=$("${GIT[@]}" merge-base HEAD origin/main 2>/dev/null); then
  changes=$(
    "${GIT[@]}" -c diff.external= diff --no-ext-diff --no-textconv "$base" -- "${paths[@]}"
    # symlink の先は読まない（sandbox の外で ~/.ssh などを読むのを避ける）
    "${GIT[@]}" ls-files --others --exclude-standard -- "${paths[@]}" | while IFS= read -r f; do
      if [ -L "$f" ]; then
        printf '%s -> %s\n' "$f" "$(readlink "$f")"
      elif [ -f "$f" ]; then
        printf '%s %s\n' "$f" "$("${GIT[@]}" hash-object --no-filters -- "$f")"
      else
        printf '%s\n' "$f"
      fi
    done
  )
else
  changes="base-unknown"
fi
[ -n "$changes" ] || exit 0

session=$(jq -r '.session_id // empty' <<<"$INPUT" 2>/dev/null | tr -c 'A-Za-z0-9_-' '_')
[ -n "$session" ] || exit 0

# 同じ変更で 2 回目の Stop は通す。変更が変わるとまた止める
sig=$(printf '%s' "$changes" | cksum | cut -d' ' -f1)
state_dir="${TMPDIR:-/tmp}/dotfiles-stop-hook"
state="$state_dir/$session"
[ -f "$state" ] && [ "$(cat "$state")" = "$sig" ] && exit 0
# 状態を書けないと毎回止まって終われないので、書けなければ止めない
mkdir -p "$state_dir" 2>/dev/null && printf '%s\n' "$sig" >"$state" 2>/dev/null || exit 0

echo "configs/claude/hooks か settings.json を変えています。次の 3 つを Bash ツールで実行し、結果を確認してから終わってください。" >&2
echo "bash configs/claude/hooks/test-pretooluse-validate-command.sh" >&2
echo "bash configs/claude/hooks/test-pretooluse-pr-body.sh" >&2
echo "bash configs/claude/hooks/test-pretooluse-added-comments.sh" >&2
exit 2
