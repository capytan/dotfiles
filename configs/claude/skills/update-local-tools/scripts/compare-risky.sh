#!/usr/bin/env bash
# 使い方: compare-risky.sh <owner/repo> <今の tag> <候補の tag> [all]
# compare の変更ファイルの一覧を出し、workflow、action.yml、.goreleaser.yml の差分から危険箇所に当たる行を出す。
# all を付けると全ファイルの patch も出す。nopatch は、読むべきファイルのうち patch が返らなかったもの。
# 変更ファイルの一覧は compare の最初のページにだけ全体の分が載る（後のページは commit だけ）ので、ページを送らない。
# gh の失敗は exit で返す（「危険箇所なし」と見分けがつかなくならないように）。
set -euo pipefail

repo=$1 cur=$2 new=$3 mode=${4:-risky}
risky='^\.github/workflows/|^\.goreleaser\.ya?ml$|(^|/)action\.ya?ml$'
f=$(mktemp)
trap 'rm -f "$f"' EXIT
gh api "repos/$repo/compare/$cur...$new?per_page=1" --jq '.files[]' > "$f"
echo "## files"
jq -r '.filename' "$f" | sort -u
echo "## nopatch"
jq -r --arg mode "$mode" --arg risky "$risky" 'select($mode == "all" or (.filename|test($risky)))
  | select(.patch == null and .status != "removed" and (.status != "renamed" or .changes > 0)) | .filename' "$f"
if [ "$mode" = all ]; then
  echo "## patches"
  jq -r '"=== \(.filename)（\(.status)）\n\(.patch // "(no patch)")"' "$f"
fi
echo "## workflows"
jq -r --arg risky "$risky" 'select(.filename|test($risky)) | "=== \(.filename)\n\(.patch // "(no patch)")"' "$f" |
  { grep -E '^===|^\+.*(curl|wget|base64|eval|uses: |secrets\.|https?://)' || true; }
