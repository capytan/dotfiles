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
# ワイルドカードや CIDR は 1 行でホストを束ねて許すので、ホスト名を 1 つずつ書かせる
check "$sandbox" 'all(.networkPolicy.allow[]; test("^([a-z0-9-]+\\.)+[a-z][a-z0-9-]*$"))' \
  "networkPolicy.allow entries must be exact hostnames"
# キーを置くと UI の allowlist を置き換えるので、mcpAllowlist と autoRun は意図して足すまで置かない
check "$permissions" 'keys == ["terminalAllowlist"]' "only terminalAllowlist is expected"
# 照合は prefix 一致なので、"git" や "git -c" の行は git push まで通す。
# 2 語目からは英字で始まる subcommand だけにし、option と shell の記号を落とす
check "$permissions" 'all(.terminalAllowlist[]; test("^[A-Za-z0-9._-]+( [a-z][a-z0-9-]*)+$"))' \
  "terminalAllowlist entries must be a command followed by subcommands only"
exit "$fail"
