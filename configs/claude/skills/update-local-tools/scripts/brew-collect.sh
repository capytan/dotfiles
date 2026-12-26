#!/usr/bin/env bash
# brew update が Homebrew の状態を変えるので、settings の allow にこの script だけ入れていない。
# 公開時刻（tap の commit 日）は gh を使うので collect.sh で取る。
set -euo pipefail
. "$(dirname "$0")/lib.sh"

d="$OUT/brew"
mkdir -p "$d"
export HOMEBREW_NO_AUTO_UPDATE=1

brew update >/dev/null
brew outdated --json=v2 > "$d/outdated.json"
brew info --json=v2 --installed | jq -r '.formulae[] | select(any(.installed[]; .installed_on_request)) | .full_name' > "$d/onreq.txt"

formulae=()
while IFS= read -r n; do formulae+=("$n"); done < <(jq -r '.formulae[].name' "$d/outdated.json")
casks=()
while IFS= read -r n; do casks+=("$n"); done < <(jq -r '.casks[].name' "$d/outdated.json")

: > "$d/info.tsv"
if [ ${#formulae[@]} -gt 0 ]; then
  brew info --json=v2 "${formulae[@]}" |
    jq -r '.formulae[] | [.full_name, .tap, .ruby_source_path, .versions.stable, (.urls.stable.url // "-"), (.homepage // "-")] | @tsv' >> "$d/info.tsv"
fi
if [ ${#casks[@]} -gt 0 ]; then
  brew info --json=v2 --cask "${casks[@]}" |
    jq -r '.casks[] | [.full_token, .tap, .ruby_source_path, .version, (.url // "-"), (.homepage // "-"), "sha256=\(.sha256)"] | @tsv' >> "$d/info.tsv"
fi

onreq_outdated=()
while IFS= read -r n; do onreq_outdated+=("$n"); done < <(jq -r '.formulae[].name' "$d/outdated.json" | grep -xFf "$d/onreq.txt" || true)

# 名前を付けずに呼ぶと、走査できない formula が 1 つでもあると止まるので、名前を渡す。
: > "$d/vulnerable.txt"
if [ ${#onreq_outdated[@]} -gt 0 ]; then
  brew outdated --vulnerable "${onreq_outdated[@]}" > "$d/vulnerable.txt" 2> "$d/vulnerable.err" || true
fi

# 列: 親 依存 今 候補
: > "$d/deps.tsv"
for f in "${onreq_outdated[@]}"; do
  brew upgrade --dry-run --formula "$f" 2>/dev/null |
    awk -v p="$f" '/Would upgrade .* dependenc/{on=1;next} /^==>/{on=0} on && NF>=3{print p"\t"$1"\t"$2"\t"$4}' >> "$d/deps.tsv"
done

echo "formula: ${#formulae[@]}（自分で入れたもの ${#onreq_outdated[@]}）、cask: ${#casks[@]}、vulnerable: $(grep -c . "$d/vulnerable.txt" || true)"
echo "出力: $d"
