#!/bin/bash
# 使い方: bash configs/claude/hooks/test-statusline.sh
set -uo pipefail

HOOKS_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK_BASH="${HOOK_BASH:-bash}"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/statusline-test.XXXXXX") || exit 1
[ -d "$TMP" ] || exit 1
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/mise/shims"
for name in jq awk sed cat dirname; do
  printf '#!/bin/sh\ntouch "%s"\necho fake\n' "$TMP/shim-called" >"$TMP/mise/shims/$name"
  chmod +x "$TMP/mise/shims/$name"
done

INPUT='{"model":{"display_name":"claude-sonnet-4-6"},"context_window":{"used_percentage":40},"cost":{"total_cost_usd":0.12,"total_duration_ms":180000}}'

pass=0
fail=0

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

# /usr/bin/jq がある環境では jq が見つからない状態を作れないので、lib を差し替える
mkdir "$TMP/nojq" "$TMP/nojq/hooks"
cp "$HOOKS_DIR/../statusline.sh" "$TMP/nojq/"
echo 'JQ_BIN=' >"$TMP/nojq/hooks/lib-hook-common.sh"
check '[Claude] (jq not found)' "$TMP/nojq/statusline.sh"

# lib が読めないときは、環境の JQ_BIN も使わない
mkdir "$TMP/nolib"
cp "$HOOKS_DIR/../statusline.sh" "$TMP/nolib/"
export JQ_BIN="$TMP/mise/shims/jq"
check '[Claude] (jq not found)' "$TMP/nolib/statusline.sh" 2>/dev/null
unset JQ_BIN

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
