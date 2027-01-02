#!/usr/bin/env bash
# configs/cursor/{sandbox,permissions}.json を確かめる。CI (.github/workflows/editor-settings.yml) も使う
set -euo pipefail
cd "$(dirname "$0")/../.."

sandbox=configs/cursor/sandbox.json
permissions=configs/cursor/permissions.json

fail=0
check() {
  # jq -e の exit code は最後の値だけで決まるので、-s で値が 1 つだけであることも検査する
  jq -es "length == 1 and (.[0] | ($2))" "$1" >/dev/null || { echo "$1: $3" >&2; fail=1; }
}

# Cursor は JSONC も読むが、jq で検査できるようにコメントを書かない
check "$sandbox" . "not valid JSON"
check "$permissions" . "not valid JSON"
# jq は重複キーの最後の値だけを残し、BOM と NUL より後ろを読み飛ばすので、内容をそのまま比べる
for f in "$sandbox" "$permissions"; do
  jq . "$f" | cmp -s - "$f" ||
    { echo "$f: must match the output of 'jq .' (reformat it with jq .)" >&2; fail=1; }
done
check "$sandbox" '.networkPolicy.default == "deny" and .readBoundary == "workspace"' \
  "networkPolicy.default must be deny and readBoundary workspace"
# type が insecure_none だと sandbox が丸ごと無効になる
check "$sandbox" '.type == "workspace_readwrite" and keys == ["networkPolicy", "readBoundary", "type"]
  and (.networkPolicy | keys == ["allow", "default"] and (.allow | type == "array"))' \
  "type must be workspace_readwrite, with no unknown keys and networkPolicy.allow an array"
# ワイルドカードや CIDR は 1 行でホストを束ねて許すので、ホスト名を 1 つずつ書かせる
check "$sandbox" 'all(.networkPolicy.allow[]; test("^([a-z0-9-]+\\.)+[a-z][a-z0-9-]*\\z"))' \
  "networkPolicy.allow entries must be exact hostnames"
# キーを置くと UI の allowlist を置き換えるので、mcpAllowlist と autoRun は意図して足すまで置かない
check "$permissions" 'keys == ["terminalAllowlist"]' "only terminalAllowlist is expected"
# 行が読み取りだけかは行の形から判定できないので、空で固定する。照合は prefix 一致で、
# "gh pr" の行は gh pr merge まで通す。行を足すときはここの期待値も変える
check "$permissions" '.terminalAllowlist == []' "terminalAllowlist must be empty"
exit "$fail"
