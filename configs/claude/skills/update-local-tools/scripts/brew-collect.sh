#!/usr/bin/env bash
# brew update が Homebrew の状態を変えるので、settings の allow にこの script だけ入れていない。
# 公開時刻（tap の commit 日）は gh を使うので collect.sh で取る。
set -euo pipefail
. "$(dirname "$0")/lib.sh"

d="$OUT/brew"
mkdir -p "$d"
rm -f "$d/done"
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

# 列: 親 依存 今 候補（今が「-」の依存は新しく入る）。依存には、親を上げると一緒に上がる dependents も入る。
: > "$d/deps.tsv"
: > "$d/source-build.txt"
for f in ${onreq_outdated[@]+"${onreq_outdated[@]}"}; do
  if ! plan=$(brew upgrade --dry-run --formula "$f" 2>"$d/dryrun.err"); then
    echo "brew upgrade --dry-run --formula $f が失敗: $(tail -3 "$d/dryrun.err")" >&2
    exit 1
  fi
  # 依存が表から抜けたまま親と一緒に入らないように、知らない見出しと、見出しの件数に足りない行は失敗にする。
  awk -v p="$f" -v src="$d/source-build.txt" '
    function short() { if (want > 0) bad = "見出しの件数だけ行を読めない: " head }
    /^==>/ {
      short(); want = 0; head = $0
      if ($0 ~ /^==> Would (upgrade|install) [0-9]+ (dependenc(y|ies)|dependents?)( |:|$)/) { kind = "dep"; want = $4 }
      else if ($0 ~ /^==> [0-9]+ homebrew\/core formulae? that would build from source/) { kind = "src"; want = $2 }
      else if ($0 !~ /^==> (Would upgrade [0-9]+ (requested )?outdated packages?|Would (install|upgrade|reinstall) [0-9]+ formulae?:|Would (run )?`brew cleanup`|Would autoremove |This operation |[0-9]+ (Deprecated or disabled|Pinned) |Not upgrading |Downloading |Fetching |Checking for dependents|No .*broken dependents)/) bad = "知らない見出し: " $0
      next
    }
    want > 0 && kind == "src" && NF == 1 { print $1 >> src; want--; next }
    want > 0 && kind == "dep" && $3 == "->" { print p"\t"$1"\t"$2"\t"$4; want--; next }
    want > 0 && kind == "dep" && (NF == 2 || $3 ~ /^\(/) { print p"\t"$1"\t-\t"$2; want--; next }
    END { short(); if (bad) { print "dry-run の出力を読めない（" p "）: " bad > "/dev/stderr"; exit 1 } }
  ' <<< "$plan" >> "$d/deps.tsv"
done

# 依存の dependents は、件数の節とまとめの節の両方に同じ行が出る。
awk '!seen[$0]++' "$d/deps.tsv" > "$d/deps.tmp"
mv "$d/deps.tmp" "$d/deps.tsv"

# 新しく入る依存は outdated に出ないので、info.tsv に足して公開時刻と確認の対象にする。
new_deps=()
while IFS= read -r n; do new_deps+=("$n"); done < <(awk -F'\t' '$3=="-"{print $2}' "$d/deps.tsv" | sort -u)
for n in ${new_deps[@]+"${new_deps[@]}"}; do
  line=$(brew info --json=v2 "$n" |
    jq -r '.formulae[] | [.full_name, .tap, .ruby_source_path, .versions.stable, (.urls.stable.url // "-"), (.homepage // "-")] | @tsv')
  [ -n "$line" ] || { echo "新しく入る依存 $n の情報が取れない" >&2; exit 1; }
  printf '%s\n' "$line" >> "$d/info.tsv"
  # dry-run が alias で出した名前は、info.tsv の名前にそろえる。
  awk -F'\t' -v OFS='\t' -v a="$n" -v b="${line%%$'\t'*}" '$2==a{$2=b} 1' "$d/deps.tsv" > "$d/deps.tmp"
  mv "$d/deps.tmp" "$d/deps.tsv"
done
missing=$(awk -F'\t' 'NR==FNR{known[$1]=1; next} !($2 in known){print $2}' "$d/info.tsv" "$d/deps.tsv" | sort -u | paste -sd' ' -)
[ -z "$missing" ] || { echo "info に無い依存がある: $missing" >&2; exit 1; }

# upstream が GitHub に無い formula の advisory は OSV で引く。脆弱性があると exit 1 になるので、結果は JSON の有無で見る。
names=()
while IFS= read -r n; do names+=("$n"); done < <(awk -F'\t' 'NF==6{print $1}' "$d/info.tsv" | sort -u)
: > "$d/vulns.json"
if [ ${#names[@]} -gt 0 ]; then
  printf '%s\n' "${names[@]}" > "$d/vulns.names"
  brew vulns --json "${names[@]}" > "$d/vulns.json" 2> "$d/vulns.err" || true
  jq -e '.findings' "$d/vulns.json" >/dev/null 2>&1 || echo "OSV の取得に失敗（check.sh が advisory=取得失敗 にする）: $(tail -1 "$d/vulns.err")" >&2
fi
touch "$d/done"

echo "formula: ${#formulae[@]}（自分で入れたもの ${#onreq_outdated[@]}）、新しく入る依存: ${#new_deps[@]}、cask: ${#casks[@]}、vulnerable: $(grep -c . "$d/vulnerable.txt" || true)"
echo "出力: $d"
