#!/usr/bin/env bash
# 使い方: compare-risky.sh <owner/repo> <今の tag> <候補の tag> [all] [<件数を書くファイル>]
# compare の変更ファイルの一覧を出し、読むべきファイル（all を付けると全ファイル）の patch と、workflow、action.yml、
# .goreleaser.yml の差分のうち危険箇所に当たる行を出す。nopatch は、読むべきファイルのうち patch が返らなかったもの。
# 判定は、表示でなく件数を書くファイルの JSON で行う（ファイル名が表示の節の区切りに化けうる）。
# 変更ファイルの一覧は compare の最初のページにだけ全体の分が載る（後のページは commit だけ）ので、ページを送らない。
# gh の失敗は exit で返す（「危険箇所なし」と見分けがつかなくならないように）。
set -euo pipefail

repo=$1 cur=$2 new=$3 mode=${4:-risky} stats=${5:-}
risky='^\.github/workflows/|^\.goreleaser\.ya?ml$|(^|/)action\.ya?ml$'
listed='(^|/)(action\.ya?ml$|Dockerfile$|\.github/workflows/|\.goreleaser\.ya?ml$|build\.rs$|setup\.py$|install[^/]*\.sh$|Makefile|configure(\.ac)?$|package\.json$|Cargo\.toml$|go\.mod$|pyproject\.toml$|requirements[^/]*\.txt$)|^dist/'
# 名前を変えたファイルは、元の名前でも読むべきファイルかを見る。
hit='def hit: (.filename|test($listed)) or ((.previous_filename // "")|test($listed));'
# 改行と行頭の「## 」を含むファイル名が、表示の節や行に化けないようにする。
safe='def safe: gsub("[\n\r]"; " ") | sub("^## "; "\\## ");'
# patch が無いと、名前だけの変更か中身も変わったかを見分けられない（バイナリは changes が 0 で返る）。
nopatch='select($mode == "all" or hit) | select((.patch // "") == "" and .status != "removed")'
f=$(mktemp)
trap 'rm -f "$f"' EXIT
gh api "repos/$repo/compare/$cur...$new?per_page=1" --jq '.files[]' > "$f"
[ -z "$stats" ] || jq -s --arg mode "$mode" --arg listed "$listed" \
  "$hit"' {files: length, nopatch: [.[] | '"$nopatch"' | .filename]}' "$f" > "$stats"
echo "## files"
jq -r "$safe"' .filename | safe' "$f" | sort -u
echo "## risky"
jq -r --arg listed "$listed" "$hit $safe"' select(hit) | .filename | safe' "$f" | sort -u
echo "## renamed"
jq -r "$safe"' select(.previous_filename != null) | "\(.previous_filename | safe) → \(.filename | safe)"' "$f"
echo "## nopatch"
jq -r --arg mode "$mode" --arg listed "$listed" "$hit $safe $nopatch"' | .filename | safe' "$f"
echo "## patches"
jq -r --arg mode "$mode" --arg listed "$listed" "$hit $safe"' select($mode == "all" or hit)
  | "=== \(.filename | safe)（\(.status)）\n\(if .previous_filename then "元の名前: \(.previous_filename | safe)\n" else "" end)\(.patch // "(no patch)")"' "$f"
echo "## workflows"
jq -r --arg risky "$risky" "$safe"' select(.filename|test($risky)) | "=== \(.filename | safe)\n\(.patch // "(no patch)")"' "$f" |
  { grep -E '^===|^\+.*(curl|wget|base64|eval|uses: |secrets\.|https?://)' || true; }
