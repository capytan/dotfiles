#!/usr/bin/env bash
# 使い方: compare-risky.sh <owner/repo> <今の tag> <候補の tag> [all]
# compare の変更ファイルの一覧を出し、読むべきファイル（all を付けると全ファイル）の patch と、workflow、action.yml、
# .goreleaser.yml の差分のうち危険箇所に当たる行を出す。nopatch は、読むべきファイルのうち patch が返らなかったもの。
# 変更ファイルの一覧は compare の最初のページにだけ全体の分が載る（後のページは commit だけ）ので、ページを送らない。
# gh の失敗は exit で返す（「危険箇所なし」と見分けがつかなくならないように）。
set -euo pipefail

repo=$1 cur=$2 new=$3 mode=${4:-risky}
risky='^\.github/workflows/|^\.goreleaser\.ya?ml$|(^|/)action\.ya?ml$'
listed='(^|/)(action\.ya?ml$|Dockerfile$|\.github/workflows/|\.goreleaser\.ya?ml$|build\.rs$|setup\.py$|install[^/]*\.sh$|Makefile|configure(\.ac)?$|package\.json$|Cargo\.toml$|go\.mod$|pyproject\.toml$|requirements[^/]*\.txt$)|^dist/'
# 名前を変えたファイルは、元の名前でも読むべきファイルかを見る。
hit='def hit: (.filename|test($listed)) or ((.previous_filename // "")|test($listed));'
f=$(mktemp)
trap 'rm -f "$f"' EXIT
gh api "repos/$repo/compare/$cur...$new?per_page=1" --jq '.files[]' > "$f"
echo "## files"
jq -r '.filename' "$f" | sort -u
echo "## risky"
jq -r --arg listed "$listed" "$hit"' select(hit) | .filename' "$f" | sort -u
echo "## renamed"
jq -r 'select(.previous_filename != null) | "\(.previous_filename) → \(.filename)"' "$f"
echo "## nopatch"
jq -r --arg mode "$mode" --arg listed "$listed" "$hit"' select($mode == "all" or hit)
  | select(.patch == null and .status != "removed" and (.status != "renamed" or .changes > 0)) | .filename' "$f"
echo "## patches"
jq -r --arg mode "$mode" --arg listed "$listed" "$hit"' select($mode == "all" or hit)
  | "=== \(.filename)（\(.status)）\n\(if .previous_filename then "元の名前: \(.previous_filename)\n" else "" end)\(.patch // "(no patch)")"' "$f"
echo "## workflows"
jq -r --arg risky "$risky" 'select(.filename|test($risky)) | "=== \(.filename)\n\(.patch // "(no patch)")"' "$f" |
  { grep -E '^===|^\+.*(curl|wget|base64|eval|uses: |secrets\.|https?://)' || true; }
