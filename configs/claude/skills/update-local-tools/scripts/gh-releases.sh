#!/usr/bin/env bash
# 使い方: gh-releases.sh <owner/repo> [<asset 名の末尾>]
# 直近 30 件の GitHub Release のうち pre-release でないものを "<tag> <published_at>" で出す。
# asset 名の末尾（darwin-arm64 など）を渡すと、それで終わる asset の名前を 3 列目にカンマ区切りで足す（無ければ空）。
# gh の --jq は --arg を取らないので jq に渡す。
set -euo pipefail

gh api "repos/$1/releases?per_page=30" |
  jq -r --arg suffix "${2:-}" '.[] | select(.prerelease|not) | "\(.tag_name) \(.published_at)" + (if $suffix == "" then "" else " " + ([.assets[].name | select(endswith($suffix))] | join(",")) end)'
