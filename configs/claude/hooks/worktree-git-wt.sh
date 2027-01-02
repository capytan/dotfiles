#!/bin/bash
# WorktreeCreate / WorktreeRemove hook: delegate to git-wt
# stdin: JSON with hook_event_name + common fields (session_id, cwd, etc.)
# stdout (WorktreeCreate only): absolute path to created worktree
# Requires: jq, git-wt (k1LoW/tap/git-wt)

set -euo pipefail

if ! command -v git-wt &>/dev/null; then
  echo "[worktree-git-wt] git-wt is not installed" >&2
  exit 1
fi

. "$(dirname "$0")/lib-hook-common.sh"

input=$(cat)

# Debug logging (enable with DEBUG_WT=1)
if [[ "${DEBUG_WT:-}" == "1" ]]; then
  # 入力には session の情報が入るので、ほかの利用者が読めない権限で作る
  (umask 077 && echo "$(date -Iseconds) $input" >>"${TMPDIR:-/tmp}/worktree-git-wt.log")
fi

hook_event=$(printf '%s' "$input" | jq -r '.hook_event_name')

case "$hook_event" in
WorktreeCreate)
    # Try .name first (blog post pattern), fall back to session_id
    wt_name=$(printf '%s' "$input" | jq -r '.name // empty')
    if [[ -z "$wt_name" ]]; then
      wt_name="wt-$(printf '%s' "$input" | jq -r '.session_id // empty' | head -c 8)"
    fi
    wt_abs_path=$(git wt "$wt_name" --nocd | tail -n 1 | xargs)
    if [[ -z "$wt_abs_path" ]]; then
      echo "[worktree-git-wt] git wt printed no worktree path" >&2
      exit 1
    fi
    echo "$wt_abs_path"
    ;;
WorktreeRemove)
    # cwd はセッションの作業ディレクトリで、消す対象とは限らないので代わりに使わない
    wt_path=$(printf '%s' "$input" | jq -r '.worktree_path // empty')
    if [[ -z "$wt_path" ]]; then
      echo "[worktree-git-wt] worktree_path is empty" >&2
      exit 1
    fi
    git wt -d "$wt_path" 2>/dev/null || true
    ;;
esac
