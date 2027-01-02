#!/usr/bin/env bash
# 使い方: check.sh [--full] [<name> ...]
#         check.sh --tags <owner/repo> <今の tag> <候補の tag> <name>（tag か repo を引けなかった候補を、手で見つけた組で確認する）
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
# 差し替えるのは compare の相手だけで、advisory は候補の repo のまま引く。
TAG_REPO="" TAG_CUR="" TAG_NEW=""
if [ "${1:-}" = --tags ]; then
  [ $# -eq 5 ] || { echo "使い方: check.sh --tags <owner/repo> <今の tag> <候補の tag> <name>" >&2; exit 1; }
  FULL_ALL=1 TAG_REPO=$2 TAG_CUR=$3 TAG_NEW=$4; shift 4
fi
NAMES=("$@")

# 判定は、要る条件を全部示せた候補だけを更新可にする。確認した側は条件の結果を C_<名前> に ok・ng（示せない）・
# fail（取得に失敗）で入れる。必要な条件は adv_conds と diff_conds が種類で決めるので、走らなかった確認は空のまま残る。
reset_conds() {
  C_repo_adv="" C_eco_adv="" C_eco_mal="" C_osv=""
  C_tags="" C_compare="" C_files="" C_patches="" C_lineage="" C_tap="" C_base=""
  OSV_USED="" OSV_NOTE=""
}

# 「確認済み」を出すのはこの関数だけにする。引数が無い、値が無い、ok でない条件があれば確認済みにしない。
judge() {
  local n v res=ok
  [ $# -gt 0 ] || res=ng
  for n in "$@"; do
    v="C_$n"
    case "${!v:-}" in
      ok) ;;
      fail) res=fail ;;
      *) [ "$res" = fail ] || res=ng ;;
    esac
  done
  case "$res" in
    ok) echo 確認済み ;;
    fail) echo 取得失敗 ;;
    *) echo 確認不可 ;;
  esac
}

adv_conds() {
  local kind=$1 name=$2 repo=$3
  case "$repo" in
    pypi:*|npm:*|go:*) echo eco_adv eco_mal ;;
    */*)
      echo repo_adv
      case "$kind:$name" in gh-ext-*|pin:pin:*/*) echo eco_adv eco_mal ;; esac ;;
  esac
  [ -z "$OSV_USED" ] || echo osv
}

# 条件を返さない種類は確認済みにならない。cask と第三者 tap は、入っている版と候補の tap のファイルや配る物を
# ここで結び付けられないので、いつも条件を返さない。新しく入る依存は比べる版が無い。
diff_conds() {
  local kind=$1 name=$2 marks=$3 core=$4
  local sha="compare files patches lineage"
  case "$kind" in
    # precompiled の拡張の cur と cand は Release の tag そのものなので、tag を引かない。
    gh-ext-*|zeno) echo "$sha" ;;
    pin) case "$name" in pin:*/*) echo "$sha" ;; *) echo "tags $sha" ;; esac ;;
    brew-*)
      [ -n "$core" ] || return 0
      if [[ "$marks" == *新しく入る* ]]; then echo tap base
      elif [[ "$marks" == *'revision だけ'* ]]; then echo tap
      else echo "tags $sha"; fi ;;
    *) echo "tags $sha" ;;
  esac
}

# $1 は結果を入れる条件の名前。
query_advisories() {
  local cond=$1 out res
  if out=$(gh api "$2" --jq "$3" 2>&1); then
    [ -z "$out" ] || echo "$out"
    res=ok
    if [ "$(grep -c '^- ' <<< "$out")" -ge 100 ]; then
      echo "advisory が 100 件以上で、全部は取れていない"
      res=ng
    fi
  else
    echo "advisory が取れない: $(tail -1 <<< "$out")"
    res=fail
    [[ "$out" != *"HTTP 404"* ]] || res=ng
  fi
  printf -v "C_$cond" '%s' "$res"
}

repo_advisories() {
  query_advisories repo_adv "repos/$1/security-advisories?per_page=100" \
    'if type != "array" then error("配列でない") else .[] end | "- \(.ghsa_id) \(.severity) \(.published_at[0:10]) \(.vulnerabilities|map("\(.vulnerable_version_range) patched=\(.patched_versions)")|join("; ")) — \(.summary)"'
}

# GitHub の /advisories は type を付けないと malware を返さないので、2 回引く。
eco_advisories() {
  local q="advisories?ecosystem=$1&affects=$2&per_page=100"
  local jq='if type != "array" then error("配列でない") else .[] end | "- \(.ghsa_id) \(.severity) \(.type) \(.vulnerabilities|map("\(.vulnerable_version_range) patched=\(.first_patched_version // .patched_versions)")|join("; ")) — \(.summary)"'
  query_advisories eco_adv "$q" "$jq"
  query_advisories eco_mal "$q&type=malware" "$jq"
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
    SCANNED|SCANNED-CANDIDATE) C_osv=ok ;;
    *) OSV_USED=1 C_osv=fail; echo "OSV の取得に失敗している（${json}）"; return 0 ;;
  esac
  OSV_USED=1
  [[ "$out" != *$'\n'* ]] || echo "${out%$'\n'*}"
  if [[ "$marks" == *新しく入る* || "$marks" == *'revision だけ'* || "${out##*$'\n'}" == SCANNED-CANDIDATE ]]; then
    OSV_NOTE="（OSV）"
  else
    OSV_NOTE="（OSV、候補版は未確認）"
  fi
}

# patch の片側（+ か -）で、今のバージョンを指す url・version・tag の行を数える。
# tag は formula 自身の url の続きの行（空白 6 つ）だけを見る（resource の tag は深い）。1.0 は 11.0 や 1.0.1 と一致させない。
version_lines() {
  local v
  v=$(printf '%s' "$2" | sed 's/[][\.*^$+?(){}|]/\\&/g')
  grep -E "^[$1](  (url|version) |      tag: )" <<< "$3" | grep -cE -- "(^|[^0-9.]|(^|[^0-9])\.)$v($|[^0-9.]|\.($|[^0-9]))"
}

# .rb の中身が指すのが、今のバージョンと revision か。version の行があれば url より優先する。
formula_is() {
  local body=$1 ver=$2 rev=$3 v
  v=$(sed -nE 's/^  version "([^"]*)".*/\1/p' <<< "$body" | head -1)
  if [ -n "$v" ]; then [ "$v" = "$ver" ] || return 1
  else [ "$(version_lines + "$ver" "$(sed 's/^/+/' <<< "$body")")" -gt 0 ] || return 1
  fi
  if [ "$rev" -gt 0 ]; then grep -qx "  revision $rev" <<< "$body"
  else ! grep -qE '^  revision ' <<< "$body"
  fi
}

# 入っている版より後の変更を飛ばさないように、今のバージョンか revision を入れた commit に着くまで patch を出す。
# 別のバージョンの revision の行でも同じ形になるので、止まる前にその commit の時点の .rb を確かめる。
revision_diff() {
  local tap=$1 p=$2 cur=$3 rev=0 ver commits sha msg patch body
  ver=$cur
  [[ "$cur" =~ ^(.*)_([0-9]+)$ ]] && ver=${BASH_REMATCH[1]} rev=${BASH_REMATCH[2]}
  if ! commits=$(gh api "repos/$tap/commits?path=$p&per_page=10" --jq '.[] | "\(.sha) \(.commit.message|split("\n")[0])"' 2>&1); then
    C_tap=fail; echo "$commits"; return
  fi
  while read -r sha msg; do
    [ -n "$sha" ] || continue
    if ! patch=$(gh api "repos/$tap/commits/$sha" 2>&1 | jq -r --arg p "$p" '.files[] | select(.filename==$p) | .patch // empty'); then
      C_tap=fail; echo "patch が取れない（${sha}）"; return
    fi
    [ -n "$patch" ] || break
    echo "=== ${sha:0:8} $msg"
    echo "$patch"
    if [ "$rev" -gt 0 ]; then
      grep -qE "^\+  revision $rev\$" <<< "$patch" && ! grep -qE "^-  revision $rev\$" <<< "$patch" || continue
    else
      [ "$(version_lines + "$ver" "$patch")" -gt 0 ] && [ "$(version_lines - "$ver" "$patch")" -eq 0 ] || continue
    fi
    if ! body=$(gh api "repos/$tap/contents/$p?ref=$sha" --jq '.content | gsub("\n";"") | @base64d' 2>&1); then
      C_tap=fail; echo "tap のファイルが取れない（${sha}）"; return
    fi
    if formula_is "$body" "$ver" "$rev"; then C_tap=ok; return; fi
  done <<< "$commits"
  C_tap=ng
  echo "今のバージョンと revision の commit に着かない。コード確認不可"
}

brew_diff() {
  local kind=$1 name=$2 cur=$3 cand=$4 repo=$5 marks=$6 core=$7 p tap url cask=0
  [ "$kind" != brew-cask ] || cask=1
  # 同じ名前の formula と cask があるので、cask の行だけにある 7 列目（sha256）で分ける。
  IFS=$'\t' read -r tap p url <<< "$(awk -F'\t' -v OFS='\t' -v n="$name" -v cask="$cask" '$1==n && (NF==7)==cask{print $2, $3, $5; exit}' "$OUT/brew/info.tsv")"
  if [ -z "$core" ]; then
    echo "コード確認不可: cask と第三者 tap はいつも要判断。手で読む材料: tap=$tap ファイル=$p url=${url}（読み方は references/brew.md）"
  fi
  case "$tap" in homebrew/core) tap=Homebrew/homebrew-core ;; homebrew/cask) tap=Homebrew/homebrew-cask ;; */*) tap="${tap%%/*}/homebrew-${tap#*/}" ;; esac
  if [[ "$marks" == *新しく入る* ]]; then
    echo "比べる版が無いのでコード確認不可。tap の formula の直近の commit:"
    local commits
    if commits=$(gh api "repos/$tap/commits?path=$p&per_page=3" --jq '.[] | "  - \(.sha[0:8]) \(.commit.message|split("\n")[0])"' 2>&1); then C_tap=ok; else C_tap=fail; fi
    echo "$commits"
    return
  fi
  if [[ "$marks" == *'revision だけ'* ]]; then
    [ -n "$core" ] || return 0
    if [ "$(rev_base "$cur")" != "$(rev_base "$cand")" ]; then
      echo "コード確認不可: ${cur} → ${cand} は revision だけの違いでない"; return
    fi
    echo "tap の formula の差分:"
    revision_diff "$tap" "$p" "$cur"
    return
  fi
  if [[ "$repo" == */* && "$repo" != homebrew/* ]] || [ -n "$TAG_REPO" ]; then
    compare_versions "$repo" "$name" "${cur%%_*}" "${cand%%_*}"
    if [ -n "$core" ] && [[ "$url" != https://github.com/* ]]; then
      echo "url が GitHub でないので、$repo が配る物のソースかは分からない"
    fi
  else
    echo "upstream が GitHub に無い。upstream のコード確認不可"
  fi
}

# tag があれば出す。戻り値 1 は無い、2 は確かめられなかったことを示す。
tag_ref() {
  local out
  if out=$(gh api "repos/$1/git/ref/tags/$2" --silent 2>&1); then echo "$2"; return 0; fi
  [[ "$out" == *"HTTP 404"* ]] || return 2
  return 1
}

resolve_tag() {
  local repo=$1 name=$2 v=$3 t
  for t in "v$v" "$v" "$name-$v" "$name@$v" "release-$(echo "$v" | tr . -)" "$name-v$v"; do
    tag_ref "$repo" "$t" && return 0
    [ $? = 1 ] || return 2
  done
}

compare_versions() {
  local repo=$1 name=$2 cur=$3 cand=$4 ct nt rc=0
  if [ -n "$TAG_REPO" ]; then
    if [[ "$TAG_CUR" != *"$cur"* || "$TAG_NEW" != *"$cand"* ]]; then
      C_tags=ng; echo "コード確認不可: 指定した tag（${TAG_CUR}・${TAG_NEW}）が ${cur}・${cand} を含まない"; return
    fi
    repo=$TAG_REPO cur=$TAG_CUR cand=$TAG_NEW
    ct=$(tag_ref "$repo" "$cur") || [ $? = 1 ] || rc=2
    nt=$(tag_ref "$repo" "$cand") || [ $? = 1 ] || rc=2
    echo "手で指定した組で確認する: $repo $cur → $cand"
  else
    ct=$(resolve_tag "$repo" "$name" "$cur") || rc=$?
    nt=$(resolve_tag "$repo" "$name" "$cand") || rc=$?
  fi
  if [ "$rc" != 0 ]; then
    C_tags=fail
    echo "tag を引けない（$repo の ${cur}・${cand}）"
  elif [ -n "$ct" ] && [ -n "$nt" ]; then
    C_tags=ok
    show_compare "$repo" "$ct" "$nt"
  else
    C_tags=ng
    echo "tag が見つからない（$repo の ${cur}・${cand}）。手で探すか、コード確認不可"
  fi
}

# compare の全文の「## <名前>」の節を出す。表示にだけ使い、判定には使わない（ファイル名が節の区切りに化けうる）。
section() { awk -v s="## $1" '$0==s{on=1;next} /^## /{on=0} on' "$2"; }

# 4 番目の引数の all は、repo のファイルをそのまま実行するもの（action、script の拡張、zeno）に付ける。
show_compare() {
  local repo=$1 cur=$2 new=$3 mode=${4:-risky}
  # 同じ名前の候補（別の SHA の action、formula と cask）が全文を上書きしないようにする。
  local id="${FILE_ID}_${cur}..$new"
  local f="$COMPARE/${id//\//_}.txt"
  local stats="$f.stats.json"
  if ! bash "$SCRIPTS/compare-risky.sh" "$repo" "$cur" "$new" "$mode" "$stats" > "$f" 2>&1; then
    if grep -q 'HTTP 404' "$f"; then C_compare=ng; else C_compare=fail; fi
    echo "compare が失敗（$cur...${new}）: $(tail -1 "$f")"
    return
  fi
  C_compare=ok
  # 今の commit から進んだ commit でなければ、compare は今との違いを全部は示さない。
  local where
  if ! where=$(bash "$SCRIPTS/tip-status.sh" "$repo" "$cur" "$new" 2>&1); then
    C_lineage=fail; echo "コード確認不可: 候補の位置を判定できない（$(tail -1 <<< "$where")）"
  elif [ "$where" = 候補あり ]; then
    C_lineage=ok
  else
    C_lineage=ng; echo "コード確認不可: 候補の位置が「${where}」"
  fi
  local files nfiles nnopatch nopatch renamed why=""
  files=$(section files "$f")
  # 件数と patch の欠けは、表示の文字列でなく API の JSON から数えた値を使う。
  if ! nfiles=$(jq -e '.files' "$stats") || ! nnopatch=$(jq -e '.nopatch | length' "$stats"); then
    C_files=fail C_patches=fail; echo "コード確認不可: 変更ファイルを数えられない"; return
  fi
  nopatch=$(jq -r '.nopatch | map(gsub("[\n\r]"; " ")) | join(" ")' "$stats")
  C_files=ng
  if [ "$nfiles" -eq 0 ]; then why="変更ファイルが 0 件"
  elif [ "$nfiles" -ge 300 ]; then why="変更ファイルが上限の 300 件で、全部は取れていない"
  else C_files=ok
  fi
  if [ "$nnopatch" -eq 0 ]; then C_patches=ok
  else C_patches=ng; why="${why:+${why}、}patch が返らないファイルがある: $nopatch"
  fi
  [ -z "$why" ] || echo "コード確認不可: $why"
  if [ "$mode" = all ]; then
    echo "変更ファイル $nfiles 件:"
    sed 's/^/  - /' <<< "$files"
    echo "action.yml の差分:"
    awk '/^## patches/{on=1;next} /^## /{on=0} on && /^=== /{show=($0 ~ /(^=== |\/)action\.ya?ml（/)} on && show' "$f" | sed 's/^/    /'
  else
    echo "変更ファイル $nfiles 件。危険箇所に当たるファイル（patch は全文）:"
    section risky "$f" | grep -v '^dist/' | sed 's/^/  - /' | head -40
    section risky "$f" | grep '^dist/' | head -20 | sed 's/^/  - /'
  fi
  renamed=$(section renamed "$f")
  [ -z "$renamed" ] || { echo "名前が変わったファイル:"; sed 's/^/  - /' <<< "$renamed" | head -40; }
  echo "SHA で固定していない uses:（追加行）"
  awk '/^## workflows/{on=1;next} on' "$f" | grep -E '^\+.*uses: ' | grep -vE '@[0-9a-f]{40}|uses: *(\./|\$/)' | sed -E 's/^\+ *(- )?/  /' | sort -u | head -20
  echo "workflow の差分のうち危険箇所に当たる行（uses: 以外、重複を除く）:"
  awk '/^## workflows/{on=1;next} on' "$f" | grep -v 'uses: ' | awk '/^===/ || !seen[$0]++' |
    awk '/^===/{h=$0; next} {if (h) {print "  " h; h=""} print "  " $0}' | head -40
  echo "（全文: ${f}）"
}

compare_pinned() {
  local repo=$1 cur=$2 cand=$3
  echo "今の SHA $cur → 候補の SHA ${cand}"
  show_compare "$repo" "$cur" "$cand" all
}

compare_action() {
  local repo=$1 marks=$2 cur_sha cand_sha
  cur_sha=$(sed -nE 's/.*今の SHA=([0-9a-f]{40}).*/\1/p' <<< "$marks")
  cand_sha=$(sed -nE 's/.*候補の SHA=([0-9a-f]{40}).*/\1/p' <<< "$marks")
  if [ -z "$cur_sha" ] || [ -z "$cand_sha" ]; then echo "SHA の記録が無いのでコード確認不可"; return; fi
  compare_pinned "$repo" "$cur_sha" "$cand_sha"
}

# 出力は yes、none、unknown のどれか。
attestation_of() {
  case "$(gh api "repos/$1/attestations/sha256:$2" --jq '.attestations | length' 2>&1)" in
    0|*"HTTP 404"*) echo none ;;
    ""|*[!0-9]*) echo unknown ;;
    *) echo yes ;;
  esac
}

prev_attestation() {
  local repo=$1 prev=$2 pat=$3 list dg n res=unknown
  list=$(gh api "repos/$repo/releases/tags/$prev" --jq '.assets[] | "\(.digest // "null") \(.name)"' 2>/dev/null) || { echo unknown; return; }
  while read -r dg n; do
    case "$n" in *checksums*|*.sha256) continue ;; esac
    [[ "$n" == $pat ]] || continue
    [ "$dg" != null ] || { echo unknown; return; }
    case "$(attestation_of "$repo" "${dg#sha256:}")" in
      yes) echo yes; return ;;
      none) res=none ;;
      *) echo unknown; return ;;
    esac
  done <<< "$list"
  echo "$res"
}

# 4・5 番目の引数（前の版の tag と asset の名前）を渡さないのは uv と mise の本体で、attestation が無ければ見送る。
attest_release_asset() {
  local repo=$1 tag=$2 pat=$3 prev=${4:-} prevpat=${5:-} d a n=0
  d=$(mktemp -d) || { echo "署名を確認できない: 一時ディレクトリを作れない"; return; }
  if ! gh release download "$tag" -R "$repo" -p "$pat" -p '*checksums*' -p '*.sha256' -D "$d" >/dev/null 2>&1; then
    echo "署名を確認できない: asset を落とせない（${pat}）"; rm -f "$d"/*; rmdir "$d"; return
  fi
  for a in "$d"/*; do
    case "$a" in *checksums*|*.sha256) continue ;; esac
    [ -f "$a" ] || continue
    n=$((n+1))
    local sum digest state
    sum=$(shasum -a 256 "$a" | awk '{print $1}')
    # asset の名前は upstream が決めるので、jq の式に埋め込まず --arg で渡す。
    digest=$(gh api "repos/$repo/releases/tags/$tag" | jq -r --arg n "$(basename "$a")" '.assets[] | select(.name==$n) | .digest // "null"')
    case "${digest#sha256:}" in "$sum") state=一致 ;; ""|null) state=無し ;; *) state=不一致 ;; esac
    echo "- $(basename "$a"): sha256=$sum API の digest=${digest#sha256:} $state"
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
      continue
    fi
    case "$(attestation_of "$repo" "$sum")" in
      yes) echo "  attestation: 通らない（$(tail -1 "$d/.attest")）" ;;
      none)
        if [ -z "$prev" ]; then
          echo "  attestation: なし（uv と mise の本体は見送り）"
        else
          case "$(prev_attestation "$repo" "$prev" "$prevpat")" in
            none) echo "  attestation: なし（前の版 ${prev} にも無い）" ;;
            yes) echo "  attestation: なし（前の版 ${prev} にはある。要判断）" ;;
            *) echo "  attestation: なし（前の版 ${prev} を確かめられない。要判断）" ;;
          esac
        fi ;;
      *) echo "  署名を確認できない: attestation の有無を引けない" ;;
    esac
  done
  [ "$n" -gt 0 ] || echo "署名を確認できない: 落とした中に asset が無い"
  rm -f "$d"/* "$d"/.attest; rmdir "$d"
}

release_provenance() {
  # asset の差し替えの印: updated_at が published_at より後、uploader が前の版と違う。
  local repo=$1 tag=$2 prev=$3 out now old q='[.assets[].uploader.login] | unique | join(",")'
  gh api "repos/$repo/releases/tags/$tag" --jq '"author=\(.author.login) immutable=\(.immutable) published=\(.published_at)", (.assets[] | "  \(.name) uploader=\(.uploader.login) updated=\(.updated_at)")' 2>&1 | head -12
  if ! out=$(gh api "repos/$repo/releases/tags/$tag" --jq '.published_at as $p | .assets[] | select(.updated_at > $p) | "差し替えの疑い: \(.name) updated=\(.updated_at) published=\($p)"' 2>&1) ||
     ! now=$(gh api "repos/$repo/releases/tags/$tag" --jq "$q" 2>&1) ||
     ! old=$(gh api "repos/$repo/releases/tags/$prev" --jq "$q" 2>&1); then
    echo "差し替えの確認ができない（${prev}・${tag} の Release を引けない）"
    return
  fi
  [ -z "$out" ] || echo "$out"
  echo "前の版（${prev}）の uploader: $old"
  [ "$now" = "$old" ] || echo "差し替えの疑い: uploader が前の版と違う（$old → ${now}）"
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

# 出力は「yes <ファイル> <publisher>」「none <ファイル>」「unknown <理由>」のどれか。
pypi_attest() {
  local name=$1 v=$2 file url p pub
  file=$(curl -sf "https://pypi.org/pypi/$name/$v/json" |
    jq -r '[.urls[] | select(.packagetype=="bdist_wheel" and (.filename|test("macosx.*arm64|py3-none-any")))] + [.urls[] | select(.packagetype=="sdist")] | .[0].filename // empty')
  [ -n "$file" ] || { echo "unknown PyPI のファイルが分からない"; return; }
  url="https://pypi.org/integrity/$name/$v/$file/provenance"
  p=$(curl -s -o /dev/null -w '%{http_code}' -H 'Accept: application/vnd.pypi.integrity.v1+json' "$url")
  case "$p" in
    404) echo "none $file" ;;
    200)
      pub=$(curl -sf -H 'Accept: application/vnd.pypi.integrity.v1+json' "$url" | jq -r '[.attestation_bundles[].publisher | "\(.kind) \(.repository // "") \(.workflow // "")"] | unique | join(", ")')
      if [ -n "$pub" ]; then echo "yes $file $pub"; else echo "unknown provenance を読めない"; fi ;;
    *) echo "unknown provenance が取れない（HTTP ${p}）" ;;
  esac
}

pypi_provenance() {
  local name=$1 v=$2 prev=$3 res file pub
  read -r res file pub <<< "$(pypi_attest "$name" "$v")"
  case "$res" in
    yes) echo "provenance あり（${file}）: $pub" ;;
    none)
      case "$(pypi_attest "$name" "$prev")" in
        "none "*) echo "provenance なし（PyPI の hash のみ。前の版 ${prev} にも無い）: $file" ;;
        "yes "*) echo "provenance なし（前の版 ${prev} にはある。要判断）: $file" ;;
        *) echo "provenance なし（前の版 ${prev} を確かめられない。要判断）: $file" ;;
      esac ;;
    *) echo "署名を確認できない: $file${pub:+ $pub}" ;;
  esac
}

check_one() {
  local kind=$1 name=$2 cur=$3 cand=$4 pub=$5 h=$6 repo=$7 marks=$8 full=1
  local core=""
  case "$kind" in brew-formula|brew-dep) [[ "$marks" == *第三者\ tap* ]] || core=1 ;; esac
  if [ -z "$FULL_ALL" ] && [[ "$kind" != brew-* ]] && [ -n "$pub" ] && ! is_old "$pub" && ! echo "$marks" | grep -qE '脆弱性|壊れている|mise の Python'; then full=""; fi
  echo "## $kind $name: ${cur:-（新規）} → ${cand}（${h:-?} 時間）${marks:+ 印: $marks}"
  [ -z "$full" ] && echo "168 時間未満で現行版に脆弱性の印が無いので、現行版の advisory だけを見る"

  reset_conds
  FILE_ID="${kind}_${name}"
  local adv diff
  echo "### advisory"
  case "$repo" in
    pypi:*) eco_advisories pip "${repo#pypi:}" ;;
    npm:*) eco_advisories npm "${repo#npm:}" ;;
    go:*) eco_advisories go "${repo#go:}" ;;
    */*)
      repo_advisories "$repo"
      case "$kind" in gh-ext-*) eco_advisories go "github.com/$repo" ;; esac
      # action の advisory はサブディレクトリでなく repo の名前で登録される。
      case "$name" in pin:*/*) eco_advisories actions "$(echo "${name#pin:}" | cut -d/ -f1,2)" ;; esac ;;
    *) echo "upstream の repo が分からない（${repo}）" ;;
  esac
  case "$kind" in brew-formula|brew-dep) osv_advisories "$name" "$marks" ;; esac
  # shellcheck disable=SC2046
  adv=$(judge $(adv_conds "$kind" "$name" "$repo"))
  # OSV だけで確認した候補は、入っているバージョンか候補版かを値に残す。
  [ "$C_repo_adv$C_eco_adv" != "" ] || [ "$adv" != 確認済み ] || adv="$adv$OSV_NOTE"
  if [ -z "$full" ]; then
    echo "確認の記録: advisory=$adv 差分=未実施"
    return
  fi

  echo "### 署名・checksum"
  case "$kind" in
    uv-self) attest_release_asset astral-sh/uv "$cand" "uv-aarch64-apple-darwin.tar.gz" ;;
    mise-self) attest_release_asset jdx/mise "v$cand" "mise-v$cand-macos-arm64.tar.gz" ;;
    mise-tool) mise_signature "$name" ;;
    pin)
      case "$name" in
        pin:gitleaks) release_provenance "$repo" "v$cand" "v$cur"; attest_release_asset "$repo" "v$cand" "gitleaks_${cand}_linux_x64.tar.gz" "v$cur" "gitleaks_${cur}_linux_x64.tar.gz" ;;
        pin:nvim) release_provenance "$repo" "v$cand" "v$cur"; attest_release_asset "$repo" "v$cand" "nvim-linux-*.tar.gz" "v$cur" "nvim-linux-*.tar.gz" ;;
        pin:safe-chain) release_provenance "$repo" "$cand" "$cur"; attest_release_asset "$repo" "$cand" "install-safe-chain.sh" "$cur" "install-safe-chain.sh" ;;
        *) echo "署名なし（commit の SHA で固定）" ;;
      esac ;;
    uv-tool) pypi_provenance "${repo#pypi:}" "$cand" "$cur" ;;
    brew-formula|brew-dep)
      if [ -z "$core" ]; then echo "formula の sha256 のみ（第三者 tap）"
      elif grep -qxF "$name" "$OUT/brew/source-build.txt" 2>/dev/null; then echo "ソースからビルドするので attestation は検証されない（formula の sha256 のみ）"
      else echo "bottle attestation（手順 4 の install で検証）"
      fi ;;
    brew-cask) echo "cask の sha256 を brew が照合する" ;;
    gh-ext-precompiled)
      local plat=$PLAT; echo "$marks" | grep -q Rosetta && plat=darwin-amd64
      release_provenance "$repo" "$cand" "$cur"
      attest_release_asset "$repo" "$cand" "*$plat" "$cur" "*$plat" ;;
    gh-ext-script|zeno) echo "署名なし（commit で固定）" ;;
  esac

  echo "### コード確認"
  case "$kind:$name" in
    pin:pin:*/*) compare_action "$repo" "$marks" ;;
    *) case "$kind" in
    gh-ext-script|zeno) compare_pinned "$repo" "$cur" "$cand" ;;
    gh-ext-precompiled) show_compare "$repo" "$cur" "$cand" ;;
    brew-formula|brew-dep|brew-cask) brew_diff "$kind" "$name" "$cur" "$cand" "$repo" "$marks" "$core" ;;
    *)
      if [[ "$repo" == */* ]] || [ -n "$TAG_REPO" ]; then
        compare_versions "$repo" "$name" "$cur" "$cand"
      else
        echo "GitHub の repo が分からない（${repo}）。upstream を探すか、コード確認不可"
      fi ;;
  esac ;;
  esac
  # shellcheck disable=SC2046
  diff=$(judge $(diff_conds "$kind" "$name" "$marks" "$core"))
  echo "確認の記録: advisory=$adv 差分=$diff"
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
  /^## /{ out(); h=$0; a=0; u=0; s=""; w=""; r=""; sig=0; next }
  /^### /{ sig=($0 ~ /署名/) }
  /^確認の記録: /{ sub(/^確認の記録: /, ""); r=$0 }
  /^- GHSA|^- CVE|^- GO-|^- PYSEC|^- RUSTSEC|^- OSV /{ a++ }
  /^  uses: /{ u++ }
  sig && /attestation:|provenance|checksums のファイル: 不一致|digest=.* 不一致|^mise が検証|^ *署名|^差し替えの/{ sub(/^[ -]*/, ""); s = s (s ? "; " : "") $0 }
  /compare が失敗|tag が見つからない|repo が分からない|GitHub に無い|コード確認不可/{ w = w (w ? "; " : "") $0 }
  END{ out() }
' "$REPORT"
echo
echo "全文: $REPORT"
