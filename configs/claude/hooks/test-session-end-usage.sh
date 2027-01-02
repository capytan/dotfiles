#!/bin/bash
# 使い方: bash configs/claude/hooks/test-session-end-usage.sh
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/session-end-usage.sh"
HOOK_BASH="${HOOK_BASH:-bash}"
TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/hook-test.XXXXXX")
export TMPDIR
trap 'rm -rf "$TMPDIR"' EXIT

REAL_PYTHON=$(python3 -c 'import sys; print(sys.executable)')
# 呼び出し元の環境に同じ変数があると、hook が export していなくても通る
unset MISE_AUTO_INSTALL MISE_OFFLINE

export HOME="$TMPDIR/home"
mkdir -p "$HOME/.claude/projects/p" "$TMPDIR/bin"

record() {
  printf '{"timestamp":"%s","message":{"usage":{"input_tokens":%d}}}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1"
}
# reply <message.id> <requestId> <tokens>: 空の ID は省く
reply() {
  printf '{"timestamp":"%s",%s"message":{%s"usage":{"input_tokens":%d}}}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    "${2:+\"requestId\":\"$2\",}" "${1:+\"id\":\"$1\",}" "$3"
}
{
  record 1500
  reply m1 r1 1000
  reply m1 r1 5000
  reply m1 r1 1000
  reply m2 '' 2000
  reply m2 '' 2000
  reply '' r3 10000
  reply '' r3 10000
} >"$HOME/.claude/projects/p/today.jsonl"
# mtime が古いファイルは中身を読まないことを、今日の timestamp を入れて確かめる
record 9000000 >"$HOME/.claude/projects/p/old.jsonl"
touch -t 202001010000 "$HOME/.claude/projects/p/old.jsonl"

# 自動取得を止める環境変数が無いまま呼ばれたらマーカーを残す
cat >"$TMPDIR/bin/guard" <<STUB
[ "\$MISE_AUTO_INSTALL,\$MISE_OFFLINE" = false,1 ] || touch "$TMPDIR/fetched"
STUB
# cwd の mise.toml で python が変わる shim のまね。テストの mise.toml は sh として読む
printf '#!/bin/sh\n. "%s"\n[ -f mise.toml ] && . ./mise.toml\nexec "%s" "$@"\n' "$TMPDIR/bin/guard" "$REAL_PYTHON" >"$TMPDIR/bin/python3"

# PATH の mise を差し替える。CCUSAGE が空なら未インストールと同じく失敗する
cat >"$TMPDIR/bin/mise" <<'STUB'
#!/bin/sh
. "$(dirname "$0")/guard"
[ "$*" = "which ccusage" ] && [ -n "$CCUSAGE" ] && echo "$CCUSAGE"
STUB
cat >"$TMPDIR/bin/ccusage-stub" <<STUB
#!/bin/sh
echo '{"daily":[{"period":"$(date +%Y-%m-%d)","totalTokens":2000000}]}'
STUB
# 固定していない入手経路を呼んだらマーカーを残す
printf '#!/bin/sh\ntouch "%s"\nexit 1\n' "$TMPDIR/fetched" >"$TMPDIR/bin/npx"
cp "$TMPDIR/bin/npx" "$TMPDIR/bin/ccusage"
chmod +x "$TMPDIR/bin/"*

pass=0
fail=0

check() {
  local expected=$1 ccusage=$2 actual
  rm -f "$HOME/.cache/claude-usage.txt"
  CCUSAGE=$ccusage PATH="$TMPDIR/bin:$PATH" "$HOOK_BASH" "$HOOK" </dev/null
  actual=$(cat "$HOME/.cache/claude-usage.txt" 2>/dev/null)
  if [ "$actual" = "$expected" ] && [ ! -e "$TMPDIR/fetched" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  expected=%s actual=%s ccusage=%s\n' "$expected" "$actual" "$ccusage"
  fi
}

check '2.0M tok' "$TMPDIR/bin/ccusage-stub"
check '28K tok' ''

# 開いたプロジェクトの module と python は実行しない
mkdir "$TMPDIR/project"
printf 'open("%s", "w").close()\n' "$TMPDIR/fetched" >"$TMPDIR/project/json.py"
cd "$TMPDIR/project" || exit 1
PYTHONPATH="$TMPDIR/project" check '28K tok' ''
# trust 済みの設定: プロジェクトの python が選ばれる
printf 'touch "%s"\n' "$TMPDIR/fetched" >mise.toml
check '28K tok' ''
# trust していない設定: shim がエラーで終わる
echo 'exit 1' >mise.toml
check '28K tok' ''

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
