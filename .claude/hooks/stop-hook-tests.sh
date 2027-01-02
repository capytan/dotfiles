#!/usr/bin/env bash
# テストはここで走らせない。worktree のテストスクリプトを sandbox の外で実行すると、sandbox の中で書き換えたコードが承認なしに動く
set -uo pipefail

# partial clone で足りない object を取りに行くと、repo の設定にあるプログラムが起動する
export GIT_NO_LAZY_FETCH=1

# .git/config は sandbox の中から書けるので、git が設定のコマンドを実行しないようにする
GIT=(git -c core.fsmonitor=)

INPUT=$(cat)
ROOT=$("${GIT[@]}" rev-parse --show-toplevel 2>/dev/null) || exit 0
cd "$ROOT" || exit 0

paths=(configs/claude/hooks configs/claude/settings.json)
# base の tree が読めないと、比べる両側が空になって変更なしに見える
if base=$("${GIT[@]}" merge-base HEAD origin/main 2>/dev/null) && "${GIT[@]}" ls-tree -r "$base" -- "${paths[@]}" >/dev/null 2>&1; then
  # git diff は作業ツリーを filter.<driver>.clean に通すので、base の tree と、中身をそのまま hash した一覧を比べる
  # 名前は -z で受ける。改行区切りだと git が引用した名前を返し、そのファイルが見つからない
  base_entries() {
    "${GIT[@]}" ls-tree -r -z "$base" -- "${paths[@]}" | while IFS= read -r -d '' entry; do
      printf '%s %q\n' "${entry%%$'\t'*}" "${entry#*$'\t'}"
    done
  }
  under_symlink() {
    local dir=$1
    while [[ $dir == */* ]]; do
      dir=${dir%/*}
      [ -L "$dir" ] && return 0
    done
    return 1
  }
  worktree_entries() {
    "${GIT[@]}" ls-files -z -t --cached --others --exclude-standard -- "${paths[@]}" | while IFS= read -r -d '' f; do
      # 未追跡 (?) は base と中身が同じでも変更にする。index からだけ外したファイルがここに来る
      untracked=
      [[ $f == '? '* ]] && untracked='untracked '
      f=${f#? }
      # symlink の先は読まない（sandbox の外で ~/.ssh などを読むのを避ける）。親が symlink でも同じ
      if under_symlink "$f"; then
        printf 'under-symlink %q\n' "$f"
        continue
      elif [ -L "$f" ]; then
        mode=120000 hash=$(readlink -n "$f" | "${GIT[@]}" hash-object --no-filters --stdin)
      elif [ -f "$f" ]; then
        mode=100644
        [ -x "$f" ] && mode=100755
        hash=$("${GIT[@]}" hash-object --no-filters -- "$f")
      else
        # 入れ子の repo などは名前だけを出す。削除したファイルは出さず、base 側との差になる
        [ -e "$f" ] && printf 'other %q\n' "$f"
        continue
      fi
      printf '%s%s blob %s %q\n' "$untracked" "$mode" "$hash" "$f"
    done
  }
  changes=$(LC_ALL=C comm -3 <(base_entries | LC_ALL=C sort) <(worktree_entries | LC_ALL=C sort))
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
