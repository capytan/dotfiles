#!/bin/bash
# 使い方: bash configs/claude/hooks/test-session-end-usage.sh
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/session-end-usage.sh"
HOOK_BASH="${HOOK_BASH:-bash}"
TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/hook-test.XXXXXX")
export TMPDIR
trap 'rm -rf "$TMPDIR"' EXIT

export HOME="$TMPDIR/home"
mkdir -p "$HOME/.claude/projects/p" "$TMPDIR/bin"

record() {
  printf '{"timestamp":"%s","message":{"usage":{"input_tokens":%d}}}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1"
}
record 1500 >"$HOME/.claude/projects/p/today.jsonl"
# mtime が古いファイルは中身を読まないことを、今日の timestamp を入れて確かめる
record 9000000 >"$HOME/.claude/projects/p/old.jsonl"
touch -t 202001010000 "$HOME/.claude/projects/p/old.jsonl"

# PATH の mise を差し替える。CCUSAGE が空なら未インストールと同じく失敗する
cat >"$TMPDIR/bin/mise" <<'STUB'
#!/bin/sh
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
check '1K tok' ''

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
