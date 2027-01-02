#!/bin/bash
# 使い方: bash configs/claude/hooks/test-statusline.sh
set -uo pipefail

HOOKS_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK_BASH="${HOOK_BASH:-bash}"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/statusline-test.XXXXXX") || exit 1
[ -d "$TMP" ] || exit 1
trap 'rm -rf "$TMP"' EXIT

# PATH の先頭に置く shim。呼ばれたらマーカーを残す
mkdir -p "$TMP/mise/shims"
printf '#!/bin/sh\ntouch "%s"\necho fake\n' "$TMP/shim-called" >"$TMP/mise/shims/jq"
chmod +x "$TMP/mise/shims/jq"

INPUT='{"model":{"display_name":"claude-sonnet-4-6"},"context_window":{"used_percentage":40},"cost":{"total_cost_usd":0.12,"total_duration_ms":180000}}'

pass=0
fail=0

# check <expected> <statusline.sh>
check() {
  local expected=$1 actual
  rm -f "$TMP/shim-called"
  actual=$(printf '%s' "$INPUT" | PATH="$TMP/mise/shims:$PATH" "$HOOK_BASH" "$2" | sed $'s/\x1b\\[[0-9;]*m//g')
  if [ "$actual" = "$expected" ] && [ ! -e "$TMP/shim-called" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  expected=%s actual=%s script=%s\n' "$expected" "$actual" "$2"
  fi
}

check '[Sonnet] ████░░░░░░ 40%  $0.12  ⏱ 3m0s' "$HOOKS_DIR/../statusline.sh"

# jq の実体が見つからない場合は、JQ_BIN が空になる lib に差し替えて確かめる
mkdir "$TMP/nojq" "$TMP/nojq/hooks"
cp "$HOOKS_DIR/../statusline.sh" "$TMP/nojq/"
echo 'JQ_BIN=' >"$TMP/nojq/hooks/lib-hook-common.sh"
check '[Claude] (jq not found)' "$TMP/nojq/statusline.sh"

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
