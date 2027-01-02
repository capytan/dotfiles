#!/bin/bash
# 使い方: bash configs/claude/hooks/test-pretooluse-pr-body.sh
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/pretooluse-pr-body.sh"
HOOK_BASH="${HOOK_BASH:-bash}"
TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/hook-test.XXXXXX")
export TMPDIR
trap 'rm -rf "$TMPDIR"' EXIT

pass=0
fail=0

check() {
  local expected=$1 cmd=$2 cwd=${3:-} out actual
  out=$("$HOOK_BASH" "$HOOK" <<<"$(jq -nc --arg c "$cmd" --arg d "$cwd" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}')")
  actual=$([ -n "$out" ] && jq -r '.hookSpecificOutput.permissionDecision' <<<"$out" || echo allow)
  if [ "$actual" = "$expected" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  expected=%-5s actual=%-5s  %s\n' "$expected" "$actual" "$cmd"
  fi
}

check deny 'gh pr create --draft --body-file body.md'
check allow 'gh pr create --draft --body "直した本文"'
# ほかの hook が止めて実行されなかった再実行も、30 分の間は止めない
check allow 'gh pr create --draft --body-file body.md'
check deny 'git fetch && gh pr edit 3 --body-file other.md'
check deny 'gh pr edit 5 --body-file other.md'
check deny 'gh pr edit 5 --body-file other.md --repo org/b'
check deny 'gh pr edit 3 --body-file a.md && gh pr edit 7 --body-file b.md'
check allow 'gh pr edit 3 --title "x"'
check allow 'gh pr view 3'
check allow 'git commit -m "add gh pr create hook"'

# 別の repo や head の PR は、それぞれ 1 回止める
check deny 'cd ../a && gh pr create --body-file body.md'
check deny 'cd ../b && gh pr create --body-file body.md'
check deny 'gh pr create --head feat-a --body-file body.md'
check deny 'gh pr create -H feat-b --body-file body.md'
check deny 'gh pr create --draft --body-file body.md' "$TMPDIR"

# option の後ろの番号も edit の対象として読む
check deny 'gh pr edit --body-file a.md 21'
check deny 'gh pr edit --body-file a.md 22'
check deny 'gh pr edit --title "a b" --body-file a.md 23'
check deny 'gh pr edit --title "a b" --body-file a.md 24'

# 本文を渡さない create は止めない
check allow 'gh pr create --web --head feat-c'
check allow 'gh pr create --fill --head feat-d'
check allow 'gh pr create -f -H feat-e'
check deny 'gh pr create --fill --body "x" --head feat-f'

# 本文の option を見つけにくい書き方でも止める
nl=$'\n'
# 本文だけが違う形は同じ key になるので、case ごとに --head を変える
check deny "gh pr create --fill -H t1 \\${nl}  --body-file c.md"
check deny "gh pr create --web -H t2 --title x \\${nl}  --body 'text'"
check deny 'gh pr create --fill -H t3 -Fc.md'
check deny 'gh pr create --fill -H t4 --title "a & b" --body-file d.md'
check deny "gh pr create -H t5 --title 'fix --fill parsing' \\${nl}  --body-file e.md"
check deny "gh pr create --fill -H t6 -b'text'"
check deny 'gh pr create --fill -H t7 -Tt.md'
check deny "gh pr edit 31 \\${nl}  --body-file a.md"

# 対象が違えば、書き方によらず 2 つ目も止める
for opt in --head --repo; do
  check deny "gh pr create --draft \\${nl}  $opt o/a \\${nl}  --body-file f.md"
  check deny "gh pr create --draft \\${nl}  $opt o/b \\${nl}  --body-file f.md"
done
check deny 'gh pr create -Hfa --body-file g.md'
check deny 'gh pr create -Hfb --body-file g.md'
check deny 'gh pr create -H fc --body "use --head example here"'
check deny 'gh pr create -H fd --body "use --head example here"'
check deny "gh pr edit --body 'l1${nl}l2' 41"
check deny "gh pr edit --body 'l1${nl}l2' 42"

# 本文だけを直した再実行は通す
check deny 'gh pr create -H fe --body "uses --head foo"'
check allow 'gh pr create -H fe --body "shorter"'

# heredoc の中の引用符で、後ろの対象が読み飛ばされない
check deny "cat >b.md <<'EOF'${nl}don't${nl}EOF${nl}gh pr create -H ff --body-file b.md"
check deny "cat >b.md <<'EOF'${nl}don't${nl}EOF${nl}gh pr create -H fg --body-file b.md"

# pr の前の repo の指定は、後ろに書いた形と同じ判定にする
i=0
for opt in '-R o/r' '-Ro/r' '--repo o/r' '--repo=o/r' '-R "o/r"'; do
  i=$((i + 1))
  check deny "gh $opt pr create -H p$i --body-file h.md"
  check allow "gh $opt pr create -H p$i --body-file h.md"
  check deny "gh $opt pr edit 5$i --body-file h.md"
  check allow "gh $opt pr edit 5$i --title x"
done
check allow 'gh -R o/r pr create --web -H p6'
check allow 'gh --repo=o/r pr create --fill -H p7'
check deny 'git fetch && gh -R o/r pr create -H p8 --body-file h.md'
check deny "gh -R o/r \\${nl}  pr create -H p9 --body-file h.md"
check deny 'gh -R o/a pr create -H pa --body-file h.md'
check deny 'gh -R o/b pr create -H pa --body-file h.md'
check deny 'gh -R o/r pr create -H pb --body "長い本文"'
check allow 'gh -R o/r pr create -H pb --body "直した本文"'
check allow 'gh -R o/r pr view 3'

# 語の途中の行継続、値やフラグの引用、コマンド置換、pr の後ろの指定、gh の前の語、new
i=0
for cmd in \
  "gh pr cre\\${nl}ate --body x" \
  "gh pr ed\\${nl}it 61 --body x" \
  'gh -R "$OWNER"/r pr create --body x' \
  'gh -R="o/r" pr create --body x' \
  'gh --repo="o"/r pr edit 62 --body x' \
  'gh "--repo=o/r" pr create --body x' \
  "gh -R 'o/r' pr create --body x" \
  'gh -R $(gh repo view --json nameWithOwner -q .nameWithOwner) pr create --body x' \
  'gh -R "$(gh repo view -q .nameWithOwner)" pr create --body x' \
  'gh -R o/a -R o/b pr create --body x' \
  'gh pr -R o/r create --body-file b.md' \
  'gh pr --repo=o/r edit 63 --body-file b.md' \
  'GH_HOST=x gh -R o/r pr create --body-file b.md' \
  'A="b c" gh pr create --body x' \
  'env GH_HOST=x gh -R o/r pr create --body x' \
  'if true; then gh -R o/r pr create --body x; fi' \
  'url=$(gh -R o/r pr create --body x)' \
  'url="$(gh pr new --body x)"' \
  'gh -R o/r pr new --body-file b.md' \
  'gh pr edit 64 "--body=x"' \
  "gh -R o/r pr edit 65 '--body' x"; do
  i=$((i + 1))
  mkdir "$TMPDIR/q$i"
  check deny "$cmd" "$TMPDIR/q$i"
done
check allow 'GH_HOST=x gh pr create --web -H r1'
check allow 'gh pr -R o/r create --fill -H r2'
check allow 'gh pr new --web -H r3'
check allow 'url=$(gh pr create --fill -H r4)'
check allow 'MSG="x gh pr create" true'
check allow 'gh pr -R o/r view 3'
# 区切りをまたいで repo の指定の読み飛ばしを持ち越さない
check deny 'gh -R; gh pr create -H r5 --body x'
check allow 'gh -R; gh pr create -H r5 --body y'
check deny 'A=1 gh pr -R o/r create -H r6 --body x'
check allow 'A=1 gh pr -R o/r create -H r6 --body y'

# 値の中の区切りと入れ子の $( )
i=0
for cmd in \
  'gh -R "$(git remote get-url origin | cut -d: -f2)" pr edit 3 --body x' \
  'gh -R "$(basename $(pwd))" pr create --body x' \
  'A="b;c" gh pr create --body x' \
  'A=$(a | b) gh pr create --body x' \
  "A='b c' gh pr create --body x" \
  'gh -R `gh repo view` pr create --body x' \
  'echo "$(gh pr create --body x)"' \
  'echo "x; $(true; gh -R o/r pr create --body x)"' \
  "# it's${nl}gh -R o/r pr create --body x" \
  "cat >b.md <<'EOF'${nl}don't${nl}EOF${nl}gh -R o/r pr create --body-file b.md"; do
  i=$((i + 1))
  mkdir "$TMPDIR/s$i"
  check deny "$cmd" "$TMPDIR/s$i"
done

# 引用の中の文と、本文を変えない edit は止めない
check allow 'rg "gh pr edit|gh pr create" docs'
check allow 'git commit -m "fix; gh pr create"'
check allow "git commit -m \"fix${nl}gh pr create: note\""
check allow "gh pr edit 3 --title \"a '-b' c\""
check allow 'gh pr edit 3 --add-label x; ls "-b"'
check allow 'gh -Rgithub/x pr edit 5 --title x'

# 前に置ける語
i=0
for word in if then elif else while until do time env command exec nohup '!'; do
  i=$((i + 1))
  mkdir "$TMPDIR/w$i"
  check deny "$word gh pr create --body x" "$TMPDIR/w$i"
  check allow "$word gh pr create --body y" "$TMPDIR/w$i"
done
# 前の語は key に残り、値が違えばもう一度止まる
check deny 'GH_HOST=x gh pr create -H k1 --body x'
check deny 'GH_HOST=y gh pr create -H k1 --body x'

# エスケープや ( の後ろの # と $'…' で、後ろのコマンドを読み飛ばさない
i=0
for cmd in \
  'ls *(#qN); gh -R o/r pr create --body x' \
  'echo a\ #b; gh -R o/r pr create --body x' \
  "echo \$'don\\'t'; gh -R o/r pr create --body it\\'s" \
  'echo "x; gh pr create --body y"' \
  'echo "x; gh pr edit 3 --body y"' \
  "cat >b.md <<'E'${nl}it's${nl}E${nl}gh -R o/r pr create --body x${nl}echo \"'\"" \
  'echo "a; gh -R o/r pr create --body x' \
  'echo "$( (true); gh -R o/r pr create --body x)"' \
  '(gh -R o/r pr create)' \
  'gh -R o/r pr create>log' \
  'gh pr edit 66 "--body-file=b.md"' \
  "A=\$(a b) gh pr create --body-file - <<E${nl}x${nl}E" \
  "gh -R \$(a b) pr create --body-file - <<E${nl}x${nl}E"; do
  i=$((i + 1))
  mkdir "$TMPDIR/c$i"
  check deny "$cmd" "$TMPDIR/c$i"
done
# 単一引用符、引用の中の改行、コメントの中は実行されない
check allow "rg '\$(gh -R o/r pr create)' docs"
check allow "git commit -m \"fix${nl}gh -R o/r pr create\""
check allow 'echo "a\"; gh -R o/r pr create --body x"'
check allow 'ls # x; gh -R o/r pr create --body x'
check allow 'gh -R o/r pr create: x'

# ( ) の直後の #、heredoc の後ろ、2 つ目の $( )、区切りの直後のコメント
i=0
for cmd in \
  "(# it's${nl}gh -R o/r pr create --body x${nl}# it's${nl})" \
  "url=\$(# don't${nl}gh -R o/r pr create --body x${nl}# don't${nl})" \
  "(# \"${nl} true); gh -R o/r pr create --body x; # \"" \
  "(true)# it's${nl}gh -R o/r pr create --body x${nl}# it's" \
  "cat >b.md <<E${nl}it's${nl}E${nl}gh -R o/r pr create --body x${nl}cat <<E${nl}it's${nl}E" \
  'echo $(date) $(gh -R o/r pr create --body x)' \
  "true;# it's${nl}gh -R o/r pr create --body x${nl}# it's" \
  "true &# it's${nl}gh -R o/r pr create --body x${nl}# it's" \
  "true |# it's${nl}gh -R o/r pr create --body x${nl}# it's"; do
  i=$((i + 1))
  mkdir "$TMPDIR/p$i"
  check deny "$cmd" "$TMPDIR/p$i"
done

# エスケープした ) の後ろの # では元の分け方に戻さない
check deny 'echo a\)#b; echo "$(gh -R o/r pr create --body x)"'

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
