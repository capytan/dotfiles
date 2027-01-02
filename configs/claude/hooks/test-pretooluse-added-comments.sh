#!/bin/bash
# 使い方: bash configs/claude/hooks/test-pretooluse-added-comments.sh
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/pretooluse-added-comments.sh"
HOOK_BASH="${HOOK_BASH:-bash}"
TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/hook-test.XXXXXX")
export TMPDIR
trap 'rm -rf "$TMPDIR"' EXIT

repo="$TMPDIR/repo"
git init -q -b main "$repo"
git -C "$repo" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
git -C "$repo" update-ref refs/remotes/origin/main HEAD

pass=0
fail=0

check() {
  local expected=$1 cmd=$2 cwd=${3:-$repo} out actual json
  # bash 3.2 は here-string の中も下の HOME で実行するので、mise の jq が動くように先に作る
  json=$(jq -nc --arg c "$cmd" --arg d "$cwd" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}')
  out=$(HOME=${hook_home:-$HOME} "$HOOK_BASH" "$HOOK" <<<"$json")
  actual=$([ -n "$out" ] && jq -r '.hookSpecificOutput.permissionDecision' <<<"$out" || echo allow)
  # 直後の listed が見る
  reason=$([ -n "$out" ] && jq -r '.hookSpecificOutput.permissionDecisionReason' <<<"$out" || true)
  if [ "$actual" = "$expected" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  expected=%-5s actual=%-5s  %s\n' "$expected" "$actual" "$cmd"
  fi
}

# listed <yes|no> <text>: 直前の check で止めたときの一覧に text が出たか
listed() {
  local actual=no
  case $reason in *"$2"*) actual=yes ;; esac
  if [ "$actual" = "$1" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  listed %s expected=%s\n' "$2" "$1"
  fi
}

commit_file() {
  printf '%s\n' "$2" >"$repo/$1"
  git -C "$repo" add "$1"
  git -C "$repo" -c user.name=t -c user.email=t@example.com commit -q -m "$1"
}

commit_file a.tf 'resource "x" "y" {}'
commit_file README.md '# 見出し'
check allow 'gh pr create --draft'

commit_file b.tf "$(printf '# 理由\n# 消す')"
check allow 'git commit -m "stop gh pr create here"'
check allow 'git push'
check deny 'gh pr create --draft'
listed yes '直したら commit して push してから'
check allow 'gh pr create --draft'

# 見直してコメントを消し、行がずれた commit では止めない
commit_file b.tf "$(printf 'x\n# 理由')"
check allow 'gh pr create --draft'

# 後から足したコメントだけを出し、見せたものと消したものは出さない。出しても覚えている期限は延ばさない
: >"$TMPDIR/before"
sleep 1
commit_file c.tf '# 足した'
check deny 'gh pr create --draft'
listed yes 'c.tf:1: # 足した'
listed no 'b.tf'
if [ -n "$(find "$TMPDIR/claude-added-comments" -type f ! -name '*.stamp' -newer "$TMPDIR/before")" ]; then
  fail=$((fail + 1))
  echo 'FAIL  marker expiry extended'
fi

commit_file d.tf "$(printf '# d%s\n' $(seq 1 3000))"
check deny "cd $repo && gh pr create --draft" "$TMPDIR"
# 一覧に出しきれなかった分は次の回に出す
check deny 'gh pr create --draft'
listed yes 'd.tf:41: # d41'

# 出しきれていないコメントが残ると、後の一覧を埋める
commit_file d.tf '# cd'
hook_home=$TMPDIR check deny "cd ~/repo && gh pr create --draft" /

commit_file e.c "$(printf '#include <x.h>\n// e')"
check deny 'gh pr create --draft'
listed yes 'e.c:2: // e'
listed no '#include'

# 対象の repo の設定にあるプログラムは実行しない
printf '#!/bin/sh\ntouch "%s/ran"\n' "$TMPDIR" >"$TMPDIR/ext.sh"
chmod +x "$TMPDIR/ext.sh"
not_ran() {
  if [ -e "$TMPDIR/ran" ]; then
    fail=$((fail + 1))
    printf 'FAIL  ran external program: %s\n' "$1"
    rm "$TMPDIR/ran"
  else
    pass=$((pass + 1))
  fi
}

git -C "$repo" config diff.external "$TMPDIR/ext.sh"
commit_file f.tf '# f'
check deny 'gh pr create --draft'
not_ran diff.external
git -C "$repo" config --unset diff.external

git -C "$repo" config diff.x.textconv "$TMPDIR/ext.sh"
commit_file .gitattributes '*.tf diff=x'
commit_file g.tf '# g'
check deny 'gh pr create --draft'
not_ran textconv

# submodule の中の差分でも実行しない
git init -q -b main "$TMPDIR/sub"
printf 'x\n' >"$TMPDIR/sub/a"
git -C "$TMPDIR/sub" add a
git -C "$TMPDIR/sub" -c user.name=t -c user.email=t@example.com commit -q -m a
git -C "$repo" -c protocol.file.allow=always submodule --quiet add "$TMPDIR/sub" sub
git -C "$repo/sub" config diff.external "$TMPDIR/ext.sh"
git -C "$repo" config diff.submodule diff
commit_file h.tf '# h'
check deny 'gh pr create --draft'
not_ran 'submodule diff.external'
git -C "$repo" config --unset diff.submodule

# 名前を変えただけのファイルは、足したコメントに数えない
git -C "$repo" update-ref refs/remotes/origin/main HEAD
git -C "$repo" mv h.tf i.tf
git -C "$repo" -c user.name=t -c user.email=t@example.com commit -q -m mv
check allow 'gh pr create --draft'
git -C "$repo" update-ref refs/remotes/origin/main "$(git -C "$repo" rev-list --max-parents=0 HEAD)"

git -C "$repo" config uploadpack.allowFilter true
git clone -q --no-checkout --filter=blob:none "file://$repo" "$TMPDIR/partial"
git -C "$TMPDIR/partial" update-ref refs/remotes/origin/main "$(git -C "$repo" rev-list --max-parents=0 HEAD)"
git -C "$TMPDIR/partial" config remote.origin.uploadpack "$TMPDIR/ext.sh; git-upload-pack"
# blob が無くて差分を取れないときも、1 回は止める
check deny 'gh pr create --draft' "$TMPDIR/partial" 2>/dev/null
listed yes '差分を取れない'
not_ran 'lazy fetch'
check allow 'gh pr create --draft' "$TMPDIR/partial" 2>/dev/null

# check_form <command> [cwd]: 新しいコメントを足してから実行し、一覧に出て止まることを確かめる
forms=0
check_form() {
  forms=$((forms + 1))
  commit_file "form$forms.tf" "# form$forms."
  hook_home=$TMPDIR check deny "$1" "${2:-/}"
  listed yes "# form$forms."
}
mkdir "$repo/subdir"
ln -s "$repo" "$TMPDIR/my repo"
check_form 'gh pr create --draft' "$repo/subdir"
check_form 'cd "$HOME/repo" && gh pr create --draft'
check_form 'cd "${HOME}"/repo && gh pr create --draft'
check_form 'cd -- ~/repo && gh pr create --draft'
check_form "cd \"$TMPDIR/my repo\" && gh pr create --draft"
check_form "cd '$TMPDIR/my repo' && gh pr create --draft"
check_form "cd $TMPDIR/my\\ repo && gh pr create --draft"
check_form 'GH_HOST=x gh pr create --draft' "$repo"
check_form 'A="b c" GH_HOST=x gh pr create --draft' "$repo"
check_form 'gh -R a/b pr create --draft' "$repo"
check_form 'gh --repo=a/b pr create --draft' "$repo"
check_form 'gh pr -R a/b create --draft' "$repo"
check_form 'gh pr new --draft' "$repo"
# cd の先が分からないときは、1 回は止める
check deny 'cd "$REPO_DIR" && gh pr create --draft' "$repo"
listed yes '対象の repo が分からない'
check allow 'cd "$REPO_DIR" && gh pr create --draft' "$repo"
# 分からない cd の後でも、絶対パスの cd で対象が決まる
check_form "cd \"\$REPO_DIR\"; cd $repo && gh pr create --draft"

# 別のブランチでは、同じコマンドでもまた止める
git -C "$repo" switch -q -c other
check deny 'cd "$REPO_DIR" && gh pr create --draft' "$repo"
git -C "$repo" switch -q main

# pushd と redirect の付いた cd は、先を調べる
check_form "pushd $repo && gh pr create --draft"
check_form "cd $repo >/dev/null 2>&1 && gh pr create --draft"

# 最後まで解釈できない cd は、移動前の repo を調べて通さない
git init -q "$TMPDIR/empty"
mkdir "$repo/w & t"
ln -s "$repo/subdir" "$TMPDIR/empty/link"
# check_unknown <command>: 呼ぶたびにブランチを変え、前の deny の記録で通らないようにする
unknowns=0
check_unknown() {
  unknowns=$((unknowns + 1))
  git -C "$TMPDIR/empty" symbolic-ref HEAD "refs/heads/u$unknowns"
  check deny "$1" "$TMPDIR/empty"
  listed yes '対象の repo が分からない'
}
check_unknown "cd \"$repo/w & t\" && gh pr create --draft"
check_unknown 'popd && gh pr create --draft'
check_unknown "cd $repo && cd - && gh pr create --draft"
check_unknown "(cd $repo) && gh pr create --draft"
# -P は symlink の先の親に移る
check_form 'cd -P link/.. && gh pr create --draft' "$TMPDIR/empty"

# サブシェルの中の移動と popd の後も、元の repo のコメントを出す
check_form "(pushd $TMPDIR/empty && make); gh pr create --draft" "$repo"
check_form "(cd $TMPDIR/empty >/dev/null); gh pr create --draft" "$repo"
check_form "pushd subdir && make && popd && gh pr create --draft" "$repo"
check_form "pushd $TMPDIR/empty && popd && gh pr create --draft" "$repo"
check_form "pushd subdir; pushd $TMPDIR/empty; popd; popd; gh pr create --draft" "$repo"
check_form "(cd $repo && t=\$(git log | head -1) && gh pr create --draft)" "$TMPDIR/empty"
# 移動先が分からなくて 1 回止めた後も、足したコメントは出す
check_form 'popd && gh pr create --draft' "$repo"
check_form 'popd && gh pr create --draft' "$repo"
check_form $'gh pr \\\n  create --draft' "$repo"
check_form $'gh pr create --draft \\\n' "$repo"
check_form "cd $repo \\"$'\n'"&& gh pr create --draft" "$TMPDIR/empty"

# 作業ツリーの無い .git の中からでは差分を取れないので、1 回は止める
git -C "$repo" switch -q -c in-git-dir
check deny 'gh pr create --draft' "$repo/.git"
listed yes '作業ツリーの外'
git -C "$repo" switch -q main

# 長い行と多い行の継続でも、hook の timeout (10 秒) より十分早く終わる。bash 3.2 は長い文字列の置換が遅い
long=$(printf 'abcd efg %.0s' $(seq 1 700))
continued=$(printf '  --option value \\\n%.0s' $(seq 1 700))
check_fast() {
  local start=$SECONDS
  HOOK_BASH=/bin/bash check_form "$1" "$repo"
  if [ $((SECONDS - start)) -le 5 ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  took %ss: %.60s\n' $((SECONDS - start)) "$1"
  fi
}
check_fast "$(printf "cat > b.md <<'EOF'\n%s\nEOF\ngh pr create --body-file b.md" "$long")"
check_fast "gh pr create --body '$long'"
check_fast "$(printf "cat > b.md <<'EOF'\n%s\nEOF\ngh pr create --body-file b.md" "$(printf '日本語の本文（かっこ）(a); %.0s' $(seq 1 400))")"
check_fast "$(printf "cat > b.md <<'EOF'\n%s\nEOF\ngh pr create --body-file b.md" "$continued")"

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
