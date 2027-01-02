#!/usr/bin/env bash
# configs/cursor/{sandbox,permissions}.json を確かめる。CI (.github/workflows/editor-settings.yml) も使う
set -euo pipefail
cd "$(dirname "$0")/../.."

sandbox=configs/cursor/sandbox.json
permissions=configs/cursor/permissions.json

fail=0
check() {
  jq -e "$2" "$1" >/dev/null || { echo "$1: $3" >&2; fail=1; }
}

# Cursor は JSONC も読むが、jq で検査できるようにコメントを書かない
check "$sandbox" . "not valid JSON"
check "$permissions" . "not valid JSON"
check "$sandbox" '.networkPolicy.default == "deny" and .readBoundary == "workspace"' \
  "networkPolicy.default must be deny and readBoundary workspace"
# type が insecure_none だと sandbox が丸ごと無効になる
check "$sandbox" '.type == "workspace_readwrite" and keys == ["networkPolicy", "readBoundary", "type"]' \
  "type must be workspace_readwrite, with no keys besides networkPolicy and readBoundary"
# ワイルドカードや CIDR は 1 行でホストを束ねて許すので、ホスト名を 1 つずつ書かせる
check "$sandbox" 'all(.networkPolicy.allow[]; test("^([a-z0-9-]+\\.)+[a-z][a-z0-9-]*\\z"))' \
  "networkPolicy.allow entries must be exact hostnames"
# キーを置くと UI の allowlist を置き換えるので、mcpAllowlist と autoRun は意図して足すまで置かない
check "$permissions" 'keys == ["terminalAllowlist"]' "only terminalAllowlist is expected"
# 行が読み取りだけかは行の形から判定できないので、空で固定する。照合は prefix 一致で、
# "gh pr" の行は gh pr merge まで通す。行を足すときはここの期待値も変える
check "$permissions" '.terminalAllowlist == []' "terminalAllowlist must be empty"
exit "$fail"
