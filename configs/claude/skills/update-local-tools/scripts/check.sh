#!/usr/bin/env bash
# 使い方: check.sh [--full] [<name> ...]
# 報道の確認（WebSearch）と、差分を読んで判定するのは呼んだ側が行う。
# 168 時間未満で現行版に脆弱性の印も無い候補は、見送りが決まるので 2-2 の advisory だけを見る。
# brew の formula と cask は経過時間で見送らないので、168 時間未満でも 2-3・2-4 を見る。
# advisory を読んで現行版が影響を受けると分かった候補（修正版の例外）は、--full <name> で 2-3・2-4 も回す。
# 落とした成果物は検証だけに使い、実行しない。
set -uo pipefail
. "$(dirname "$0")/lib.sh"

TSV="$OUT/candidates.tsv"
[ -s "$TSV" ] || { echo "candidates.tsv が無い。先に collect.sh を実行する" >&2; exit 1; }
REPORT="$OUT/check.md"
COMPARE="$OUT/compare"
i=2
while [ -e "$REPORT" ]; do REPORT="$OUT/check-$i.md"; COMPARE="$OUT/compare-$i"; i=$((i+1)); done
mkdir -p "$COMPARE"
case "$(uname -m)" in arm64) PLAT=darwin-arm64 ;; *) PLAT=darwin-amd64 ;; esac

want() {
  [ ${#NAMES[@]} -eq 0 ] && return 0
  local n
  for n in ${NAMES[@]+"${NAMES[@]}"}; do [ "$n" = "$1" ] && return 0; done
  return 1
}
FULL_ALL=""
if [ "${1:-}" = --full ]; then FULL_ALL=1; shift; fi
NAMES=("$@")

# 判定は「取得できた」と記録した候補だけを更新可にするので、取得できないこと（確認不可）と
# 取得に失敗したこと（取得失敗）を分けて ADV・DIFF に残す。
query_advisories() {
  local out
  if out=$(gh api "$1" --jq "$2" 2>&1); then
    [ -z "$out" ] || head -10 <<< "$out"
    [ -n "$ADV" ] || ADV=確認済み
  else
    echo "advisory が取れない: $(tail -1 <<< "$out")"
    if [[ "$out" != *"HTTP 404"* ]]; then ADV=取得失敗; fi
  fi
}

repo_advisories() {
  query_advisories "repos/$1/security-advisories?per_page=10" \
    '.[] | "- \(.ghsa_id) \(.severity) \(.published_at[0:10]) \(.vulnerabilities|map("\(.vulnerable_version_range) patched=\(.patched_versions)")|join("; ")) — \(.summary)"'
}

eco_advisories() {
  query_advisories "advisories?ecosystem=$1&affects=$2&per_page=10" \
    '.[] | "- \(.ghsa_id) \(.severity) \(.type) \(.vulnerabilities|map("\(.vulnerable_version_range) patched=\(.first_patched_version // .patched_versions)")|join("; ")) — \(.summary)"'
}

# brew vulns は入っているバージョンを調べるので、候補版まで分かるのは、今のバージョンが無いか upstream が同じときだけ。
osv_advisories() {
  local name=$1 marks=$2 json="$OUT/brew/vulns.json" out
  grep -qxF "$name" "$OUT/brew/vulns.names" 2>/dev/null || return 0
  out=$(jq -r --arg n "$name" '
    if (.findings | type) != "array" or (.skipped_formulae | type) != "array" then error("findings か skipped_formulae が無い")
    elif (.unscanned_formulae // {})[$n] == "resolution_error" then error("formula を解決できない")
    elif (.skipped_formulae | index($n)) or ((.unscanned_formulae // {}) | has($n)) then "SKIPPED"
    else (.findings[] | select(.formula==$n) | .vulnerabilities[] | "- OSV \(.id) fixed=\(.fixed_versions | join(",")) — \(.summary // "")"),
      (if (.outdated_without_sbom // []) | index($n) then "SCANNED-CANDIDATE" else "SCANNED" end)
    end' "$json" 2>&1) || out="$out"$'\n'FAILED
  case "${out##*$'\n'}" in
    SKIPPED) return 0 ;;
    SCANNED|SCANNED-CANDIDATE) ;;
    *) ADV=取得失敗; echo "OSV の取得に失敗している（${json}）"; return 0 ;;
  esac
  [[ "$out" != *$'\n'* ]] || echo "${out%$'\n'*}"
  [ -z "$ADV" ] || return 0
  if [[ "$marks" == *新しく入る* || "$marks" == *'revision だけ'* || "${out##*$'\n'}" == SCANNED-CANDIDATE ]]; then
    ADV="確認済み（OSV）"
  else
    ADV="確認済み（OSV、候補版は未確認）"
  fi
}

# patch の片側（+ か -）で、今のバージョンを指す url・version・tag の行を数える。
# tag は formula 自身の url の続きの行（空白 6 つ）だけを見る（resource の tag は深い）。1.0 は 11.0 や 1.0.1 と一致させない。
version_lines() {
  local v
  v=$(printf '%s' "$2" | sed 's/[][\.*^$+?(){}|]/\\&/g')
  grep -E "^[$1](  (url|version) |      tag: )" <<< "$3" | grep -cE -- "(^|[^0-9.]|(^|[^0-9])\.)$v($|[^0-9.]|\.($|[^0-9]))"
}

# 入っている版より後の変更を飛ばさないように、今のバージョンか revision を入れた commit に着くまで patch を出し、
# 着いたときだけ差分を確認済みにする。
revision_diff() {
  local tap=$1 p=$2 cur=$3 rev=0 ver commits sha msg patch
  ver=$cur
  [[ "$cur" =~ ^(.*)_([0-9]+)$ ]] && ver=${BASH_REMATCH[1]} rev=${BASH_REMATCH[2]}
  if ! commits=$(gh api "repos/$tap/commits?path=$p&per_page=10" --jq '.[] | "\(.sha) \(.commit.message|split("\n")[0])"' 2>&1); then
    DIFF=取得失敗; echo "$commits"; return
  fi
  while read -r sha msg; do
    [ -n "$sha" ] || continue
    if ! patch=$(gh api "repos/$tap/commits/$sha" 2>&1 | jq -r --arg p "$p" '.files[] | select(.filename==$p) | .patch // empty'); then
      DIFF=取得失敗; echo "patch が取れない（${sha}）"; return
    fi
    [ -n "$patch" ] || break
    echo "=== ${sha:0:8} $msg"
    echo "$patch"
    if [ "$rev" -gt 0 ]; then
      grep -qE "^\+  revision $rev\$" <<< "$patch" && ! grep -qE "^-  revision $rev\$" <<< "$patch" && { DIFF=確認済み; return; }
    elif [ "$(version_lines + "$ver" "$patch")" -gt 0 ] && [ "$(version_lines - "$ver" "$patch")" -eq 0 ]; then
      DIFF=確認済み; return
    fi
  done <<< "$commits"
  echo "今のバージョンか revision を入れた commit に着かない。コード確認不可"
}

# cask と第三者 tap は url、sha256、install を tap のファイルが決めるので、upstream の compare が通っても
# tap の差分が取れなければ確認済みにしない。
brew_diff() {
  local kind=$1 name=$2 cur=$3 cand=$4 repo=$5 marks=$6 core=$7 p tap url upstream=""
  IFS=$'\t' read -r tap p url <<< "$(awk -F'\t' -v OFS='\t' -v n="$name" '$1==n{print $2, $3, $5}' "$OUT/brew/info.tsv")"
  case "$tap" in homebrew/core) tap=Homebrew/homebrew-core ;; homebrew/cask) tap=Homebrew/homebrew-cask ;; */*) tap="${tap%%/*}/homebrew-${tap#*/}" ;; esac
  if [[ "$marks" == *新しく入る* ]]; then
    echo "比べる版が無いのでコード確認不可。tap の formula の直近の commit:"
    local commits
    commits=$(gh api "repos/$tap/commits?path=$p&per_page=3" --jq '.[] | "  - \(.sha[0:8]) \(.commit.message|split("\n")[0])"' 2>&1) || DIFF=取得失敗
    echo "$commits"
    return
  fi
  if [[ "$marks" != *'revision だけ'* ]]; then
    if [[ "$repo" == */* ]] && [[ "$repo" != homebrew/* ]]; then
      [[ "$url" == *github.com* ]] || echo "url が GitHub でないので、$repo が配る物のソースかは分からない"
      compare_versions "$repo" "$name" "${cur%%_*}" "${cand%%_*}" "${name##*/}"
    else
      echo "upstream が GitHub に無い。upstream のコード確認不可"
    fi
    [ -z "$core" ] || return 0
    upstream=${DIFF:-確認不可} DIFF=""
  elif [ "$kind" = brew-cask ]; then
    upstream=確認不可
  fi
  echo "tap の formula の差分:"
  revision_diff "$tap" "$p" "$cur"
  case "$upstream" in
    ""|確認済み) ;;
    取得失敗) DIFF=取得失敗 ;;
    *) [ "$DIFF" != 確認済み ] || DIFF="" ;;
  esac
}

# 戻り値 2 は、tag の有無を確かめられなかったことを示す。
resolve_tag() {
  local repo=$1 name=$2 v=$3 t out
  for t in "v$v" "$v" "$name-$v" "$name@$v" "release-$(echo "$v" | tr . -)" "$name-v$v"; do
    if out=$(gh api "repos/$repo/git/ref/tags/$t" --silent 2>&1); then echo "$t"; return 0; fi
    [[ "$out" == *"HTTP 404"* ]] || return 2
  done
}

compare_versions() {
  local repo=$1 name=$2 cur=$3 cand=$4 label=$5 ct nt rc=0
  ct=$(resolve_tag "$repo" "$name" "$cur") || rc=$?
  nt=$(resolve_tag "$repo" "$name" "$cand") || rc=$?
  if [ "$rc" != 0 ]; then
    DIFF=取得失敗
    echo "tag を引けない（$repo の ${cur}・${cand}）"
  elif [ -n "$ct" ] && [ -n "$nt" ]; then
    show_compare "$repo" "$ct" "$nt" "$label"
  else
    echo "tag が見つからない（$repo の ${cur}・${cand}）。手で探すか、コード確認不可"
  fi
}

show_compare() {
  local repo=$1 cur=$2 new=$3 name=$4 f="$COMPARE/${4//\//_}.txt"
  if ! bash "$SCRIPTS/compare-risky.sh" "$repo" "$cur" "$new" > "$f" 2>&1; then
    grep -q 'HTTP 404' "$f" || DIFF=取得失敗
    echo "compare が失敗（$cur...${new}）: $(tail -1 "$f")"
    return
  fi
  DIFF=確認済み
  local nfiles
  nfiles=$(awk '/^## files/{on=1;next} /^## /{on=0} on' "$f" | grep -c .)
  echo "変更ファイル $nfiles 件$( [ "$nfiles" -ge 300 ] && echo '（上限の 300 件。危険箇所のみ確認になる）')。危険箇所に当たるファイル:"
  awk '/^## files/{on=1;next} /^## /{on=0} on' "$f" |
    grep -E '(^|/)(action\.ya?ml$|Dockerfile$|\.github/workflows/|\.goreleaser\.ya?ml$|build\.rs$|setup\.py$|install[^/]*\.sh$|Makefile|configure(\.ac)?$|package\.json$|Cargo\.toml$|go\.mod$|pyproject\.toml$|requirements[^/]*\.txt$)' |
    sed 's/^/  - /' | head -40
  awk '/^## files/{on=1;next} /^## /{on=0} on' "$f" | grep -E '^dist/' | head -20 | sed 's/^/  - /'
  echo "SHA で固定していない uses:（追加行）"
  awk '/^## workflows/{on=1;next} on' "$f" | grep -E '^\+.*uses: ' | grep -vE '@[0-9a-f]{40}|uses: *(\./|\$/)' | sed -E 's/^\+ *(- )?/  /' | sort -u | head -20
  echo "workflow の差分のうち危険箇所に当たる行（uses: 以外、重複を除く）:"
  awk '/^## workflows/{on=1;next} on' "$f" | grep -v 'uses: ' | awk '/^===/ || !seen[$0]++' |
    awk '/^===/{h=$0; next} {if (h) {print "  " h; h=""} print "  " $0}' | head -40
  echo "（全文: ${f}）"
}

compare_action() {
  local name=$1 repo=$2 marks=$3 cur_sha cand_sha where
  cur_sha=$(sed -nE 's/.*今の SHA=([0-9a-f]{40}).*/\1/p' <<< "$marks")
  cand_sha=$(sed -nE 's/.*候補の SHA=([0-9a-f]{40}).*/\1/p' <<< "$marks")
  if [ -z "$cur_sha" ] || [ -z "$cand_sha" ]; then echo "SHA の記録が無いのでコード確認不可"; return; fi
  where=$(bash "$SCRIPTS/tip-status.sh" "$repo" "$cur_sha" "$cand_sha" 2>&1) || where="判定できない"
  echo "今の SHA $cur_sha → 候補の SHA ${cand_sha}（${where}）"
  show_compare "$repo" "$cur_sha" "$cand_sha" "${name#pin:}-${cand_sha:0:8}"
}

attest_release_asset() {
  local repo=$1 tag=$2 pat=$3 d a
  d=$(mktemp -d) || { echo "一時ディレクトリを作れない"; return; }
  if ! gh release download "$tag" -R "$repo" -p "$pat" -p '*checksums*' -p '*.sha256' -D "$d" >/dev/null 2>&1; then
    echo "asset を落とせない（${pat}）"; rm -f "$d"/*; rmdir "$d"; return
  fi
  for a in "$d"/*; do
    case "$a" in *checksums*|*.sha256) continue ;; esac
    local sum digest
    sum=$(shasum -a 256 "$a" | awk '{print $1}')
    # asset の名前は upstream が決めるので、jq の式に埋め込まず --arg で渡す。
    digest=$(gh api "repos/$repo/releases/tags/$tag" | jq -r --arg n "$(basename "$a")" '.assets[] | select(.name==$n) | .digest // "null"')
    echo "- $(basename "$a"): sha256=$sum API の digest=${digest#sha256:} $( [ "${digest#sha256:}" = "$sum" ] && echo 一致 || echo 不一致か無し)"
    local sums
    sums=$(find "$d" -maxdepth 1 \( -name '*checksums*' -o -name '*.sha256' \) -type f)
    if [ -n "$sums" ]; then
      echo "$sums" | xargs grep -hF "$sum" >/dev/null 2>&1 && echo "  checksums のファイル: 一致" || echo "  checksums のファイル: 不一致"
    else
      echo "  checksums のファイル: 無し"
    fi
    # 端末でないと gh attestation verify は成功の詳細を出さないので、signer は JSON から取る。
    if gh attestation verify "$a" --repo "$repo" --format json --jq '.[0].verificationResult.signature.certificate.buildSignerURI' > "$d/.attest" 2>&1; then
      echo "  attestation: 検証が通った（signer: $(head -1 "$d/.attest")）"
    else
      case "$(gh api "repos/$repo/attestations/sha256:$sum" --jq '.attestations | length' 2>&1)" in
        0|*"HTTP 404"*) echo "  attestation: なし" ;;
        *) echo "  attestation: 通らない（$(tail -1 "$d/.attest")）" ;;
      esac
    fi
  done
  rm -f "$d"/* "$d"/.attest; rmdir "$d"
}

release_provenance() {
  # asset の差し替えの印: updated_at が published_at より後、uploader が前の版と違う。
  local repo=$1 tag=$2 prev=$3
  gh api "repos/$repo/releases/tags/$tag" --jq '"author=\(.author.login) immutable=\(.immutable) published=\(.published_at)", (.assets[] | "  \(.name) uploader=\(.uploader.login) updated=\(.updated_at)")' 2>&1 | head -12
  gh api "repos/$repo/releases/tags/$tag" --jq '.published_at as $p | .assets[] | select(.updated_at > $p) | "差し替えの疑い: \(.name) updated=\(.updated_at) published=\($p)"' 2>&1
  [ -n "$prev" ] && echo "前の版（${prev}）の uploader: $(gh api "repos/$repo/releases/tags/$prev" --jq '[.assets[].uploader.login] | unique | join(",")' 2>&1)"
}

# aqua には checksum しか定義が無いツールがあるので、mise が署名を検証するかは定義の中身で分ける。
mise_signature() {
  mise tool "$1" --json 2>/dev/null | jq -er '
    if (.security | type) != "array" then error("security が無い") else
      (.backend // "") as $backend |
      [.security[].type] as $t | ($t - ["checksum"]) as $signed |
      if ($signed | length) > 0 then "mise が検証（\($signed | join(","))）"
      elif ($t | length) > 0 then "署名なし（checksum のみ）"
      elif ($backend | test("^(npm|pypi|pipx):")) then "署名なし（registry の hash のみ）"
      else "署名なし（checksum の定義も無い）" end
    end' 2>/dev/null || echo "署名の情報が取れない"
}

pypi_provenance() {
  local name=$1 v=$2 file
  file=$(curl -sf "https://pypi.org/pypi/$name/$v/json" |
    jq -r '[.urls[] | select(.packagetype=="bdist_wheel" and (.filename|test("macosx.*arm64|py3-none-any")))] + [.urls[] | select(.packagetype=="sdist")] | .[0].filename // empty')
  [ -z "$file" ] && { echo "PyPI のファイルが分からない"; return; }
  local p
  p=$(curl -s -o /dev/null -w '%{http_code}' -H 'Accept: application/vnd.pypi.integrity.v1+json' "https://pypi.org/integrity/$name/$v/$file/provenance")
  if [ "$p" = 200 ]; then
    echo "provenance あり（${file}）: $(curl -s -H 'Accept: application/vnd.pypi.integrity.v1+json' "https://pypi.org/integrity/$name/$v/$file/provenance" | jq -r '[.attestation_bundles[].publisher | "\(.kind) \(.repository // "") \(.workflow // "")"] | unique | join(", ")')"
  else
    echo "provenance なし（HTTP ${p}。PyPI の hash のみ）: $file"
  fi
}

check_one() {
  local kind=$1 name=$2 cur=$3 cand=$4 pub=$5 h=$6 repo=$7 marks=$8 full=1
  local core=""
  case "$kind" in brew-formula|brew-dep) [[ "$marks" == *第三者\ tap* ]] || core=1 ;; esac
  if [ -z "$FULL_ALL" ] && [[ "$kind" != brew-* ]] && [ -n "$pub" ] && ! is_old "$pub" && ! echo "$marks" | grep -qE '脆弱性|壊れている|mise の Python'; then full=""; fi
  echo "## $kind $name: ${cur:-（新規）} → ${cand}（${h:-?} 時間）${marks:+ 印: $marks}"
  [ -z "$full" ] && echo "168 時間未満で現行版に脆弱性の印が無いので、現行版の advisory だけを見る"

  ADV="" DIFF=""
  echo "### advisory"
  case "$repo" in
    pypi:*) eco_advisories pip "${repo#pypi:}" ;;
    npm:*) eco_advisories npm "${repo#npm:}" ;;
    go:*) eco_advisories go "${repo#go:}" ;;
    */*)
      repo_advisories "$repo"
      case "$kind" in gh-ext-*) eco_advisories go "github.com/$repo" ;; esac
      case "$name" in pin:*/*) eco_advisories actions "${name#pin:}" ;; esac ;;
    *) echo "upstream の repo が分からない（${repo}）" ;;
  esac
  case "$kind" in brew-formula|brew-dep) osv_advisories "$name" "$marks" ;; esac
  if [ -z "$full" ]; then
    echo "確認の記録: advisory=${ADV:-確認不可} 差分=未実施"
    return
  fi

  echo "### 署名・checksum"
  case "$kind" in
    uv-self) attest_release_asset astral-sh/uv "$cand" "uv-aarch64-apple-darwin.tar.gz" ;;
    mise-self) attest_release_asset jdx/mise "v$cand" "mise-v$cand-macos-arm64.tar.gz" ;;
    mise-tool) mise_signature "$name" ;;
    pin)
      case "$name" in
        pin:gitleaks) release_provenance "$repo" "v$cand" "v$cur"; attest_release_asset "$repo" "v$cand" "gitleaks_${cand}_linux_x64.tar.gz" ;;
        pin:nvim) release_provenance "$repo" "v$cand" "v$cur"; attest_release_asset "$repo" "v$cand" "nvim-linux-*.tar.gz" ;;
        pin:safe-chain) release_provenance "$repo" "$cand" "$cur"; attest_release_asset "$repo" "$cand" "install-safe-chain.sh" ;;
        *) echo "署名なし（commit の SHA で固定）" ;;
      esac ;;
    uv-tool) pypi_provenance "${repo#pypi:}" "$cand" ;;
    brew-formula|brew-dep)
      if [ -z "$core" ]; then echo "formula の sha256 のみ（第三者 tap）"
      elif grep -qxF "$name" "$OUT/brew/source-build.txt" 2>/dev/null; then echo "ソースからビルドするので attestation は検証されない（formula の sha256 のみ）"
      else echo "bottle attestation（手順 4 の install で検証）"
      fi ;;
    brew-cask) echo "cask の sha256 を brew が照合する" ;;
    gh-ext-precompiled)
      local plat=$PLAT; echo "$marks" | grep -q Rosetta && plat=darwin-amd64
      release_provenance "$repo" "$cand" "$cur"
      attest_release_asset "$repo" "$cand" "*$plat" ;;
    gh-ext-script|zeno) echo "署名なし（commit で固定）" ;;
  esac

  echo "### コード確認"
  case "$kind:$name" in
    pin:pin:*/*) compare_action "$name" "$repo" "$marks" ;;
    *) case "$kind" in
    gh-ext-script|zeno) show_compare "$repo" "$cur" "$cand" "$name" ;;
    gh-ext-precompiled) show_compare "$repo" "$cur" "$cand" "$name" ;;
    brew-formula|brew-dep|brew-cask) brew_diff "$kind" "$name" "$cur" "$cand" "$repo" "$marks" "$core" ;;
    *)
      if [[ "$repo" == */* ]]; then
        compare_versions "$repo" "$name" "$cur" "$cand" "$name"
      else
        echo "GitHub の repo が分からない（${repo}）。upstream を探すか、コード確認不可"
      fi ;;
  esac ;;
  esac
  echo "確認の記録: advisory=${ADV:-確認不可} 差分=${DIFF:-確認不可}"
}

{
  echo "# 侵害の事前確認（基準時刻 $(base_time)）"
  while IFS=$'\t' read -r -u 3 kind name cur cand pub h repo marks; do
    cur=$(undash "$cur"); cand=$(undash "$cand"); pub=$(undash "$pub"); h=$(undash "$h"); repo=$(undash "$repo"); marks=$(undash "$marks")
    [ -n "$cand" ] || continue
    want "$name" || continue
    echo
    check_one "$kind" "$name" "$cur" "$cand" "$pub" "$h" "$repo" "$marks"
  done 3< "$TSV"
} > "$REPORT" 2>&1

# 全候補だと千行を超えるので、表示は候補ごとの要約にし、全文は REPORT を Read で読む。
awk '
  function out() { if (h) print h " | advisory " a " 件" (u ? " | SHA 固定でない uses " u " 件" : "") (s ? " | " s : "") (w ? " | " w : "") " | " (r ? r : "確認の記録なし") }
  /^## /{ out(); h=$0; a=0; u=0; s=""; w=""; r=""; next }
  /^確認の記録: /{ sub(/^確認の記録: /, ""); r=$0 }
  /^- GHSA|^- CVE|^- GO-|^- PYSEC|^- RUSTSEC|^- OSV /{ a++ }
  /^  uses: /{ u++ }
  /attestation:|provenance|checksums のファイル: 不一致|digest=.*不一致|^mise が検証|^署名|^差し替えの疑い/{ sub(/^[ -]*/, ""); s = s (s ? "; " : "") $0 }
  /compare が失敗|tag が見つからない|repo が分からない|GitHub に無い|コード確認不可/{ w = w (w ? "; " : "") $0 }
  END{ out() }
' "$REPORT"
echo
echo "全文: $REPORT"
