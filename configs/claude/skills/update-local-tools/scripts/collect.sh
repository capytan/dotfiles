#!/usr/bin/env bash
# 承認なしで sandbox の外で走るので、読み取りだけにしてツールを更新しない。
# brew は brew update が要るので brew-collect.sh（allow に入れない）に分け、その出力（$OUT/brew/）を読む。
# candidates.tsv の列（check.sh が読む）: kind name cur cand published hours repo marks
#   kind は uv-self uv-tool mise-self mise-tool brew-formula brew-dep brew-cask gh-ext-precompiled gh-ext-script zeno pin
#   cand が空の行は候補なし（168 時間以上たった新しい版が無い）。marks は「;」区切りの印
set -uo pipefail
. "$(dirname "$0")/lib.sh"

date -u +%Y-%m-%dT%H:%M:%SZ > "$OUT/base-time"
TSV="$OUT/candidates.tsv"
ERR="$OUT/collect-errors.txt"
: > "$TSV"
: > "$ERR"
C=$(cutoff)
case "$(uname -m)" in arm64) PLAT=darwin-arm64 ;; *) PLAT=darwin-amd64 ;; esac

err() { echo "$*" >> "$ERR"; }

# 入力は新しい順に並んでいる前提。引数を付けると asset の無い release を飛ばす。
newest_old() {
  local need_asset=${1:-} tag pub assets
  while read -r tag pub assets; do
    [ -n "$need_asset" ] && [ -z "$assets" ] && continue
    if is_old "$pub"; then echo "$tag $pub $assets"; return; fi
  done
}

collect_uv_self() {
  local cur line tag pub marks=""
  cur=$(command uv --version | awk '{print $2}')
  bash "$SCRIPTS/gh-releases.sh" astral-sh/uv > "$OUT/uv-releases.txt" || { err "uv: Release が取れない"; return; }
  line=$(newest_old < "$OUT/uv-releases.txt")
  read -r tag pub _ <<< "$line"
  if [ -z "$line" ] || ! ver_lt "$cur" "$tag"; then row uv-self uv "$cur" "" "" "" astral-sh/uv ""; return; fi
  [ "$(major_prefix uv "$cur")" != "$(major_prefix uv "$tag")" ] && marks="メジャー跨ぎ"
  row uv-self uv "$cur" "$tag" "$pub" "$(hours_since "$pub")" astral-sh/uv "$marks"
}

# 標準入力の "<版> <公開時刻>" から、168 時間以上たち cur より新しい同じメジャーの最新を "<版> <公開時刻> <メジャーを跨ぐ版> <その公開時刻>" で出す。
# 呼んだ側の read は先頭の空白を詰めるので、空の列は「-」で出す。
pick_candidate() {
  local name=$1 cur=$2 best="" bestpub="" cross="" crosspub="" v t
  while read -r v t; do
    is_old "$t" || continue
    ver_lt "$cur" "$v" || continue
    if [ "$(major_prefix "$name" "$cur")" = "$(major_prefix "$name" "$v")" ]; then
      if [ -z "$best" ] || ver_lt "$best" "$v"; then best=$v bestpub=$t; fi
    elif [ -z "$cross" ] || ver_lt "$cross" "$v"; then cross=$v crosspub=$t
    fi
  done
  echo "${best:--} ${bestpub:--} ${cross:--} ${crosspub:--}"
}

pypi_candidate() {
  local name=$1 cur=$2
  curl -sf "https://pypi.org/pypi/$name/json" |
    jq -r '.releases | to_entries[] | select(any(.value[]; .yanked|not)) | select(.key|test("^[0-9]+(\\.[0-9]+)*$")) | "\(.key) \(.value|map(.upload_time_iso_8601)|min)"' > "$OUT/pypi-$name.txt" || return 1
  pick_candidate "$name" "$cur" < "$OUT/pypi-$name.txt"
}

collect_uv_tools() {
  local tool_dir pydir name cur home marks best pub cross crosspub listed
  tool_dir=$(command uv tool dir) || { err "uv tool dir が失敗"; return; }
  pydir=$(command uv python dir)
  listed=$(command uv tool list --show-version-specifiers 2>&1) || true
  echo "$listed" > "$OUT/uv-tool-list.txt"
  for d in "$tool_dir"/*/; do
    name=$(basename "$d")
    marks=""
    if [ ! -f "$d/pyvenv.cfg" ] || echo "$listed" | grep -q "Tool \`$name\` environment not found"; then marks="壊れている"; fi
    cur=$(echo "$listed" | awk -v n="$name" '$1==n{sub(/^v/,"",$2); print $2; exit}')
    if [ -z "$cur" ]; then
      cur=$(ls -d "$d"/lib/python*/site-packages/*.dist-info 2>/dev/null | sed -nE "s#.*/$(echo "$name" | tr '-' '_')-([^-]+)\.dist-info#\1#ip" | head -1)
    fi
    home=$(sed -nE 's/^home = //p' "$d/pyvenv.cfg" 2>/dev/null)
    case "$home" in "$pydir"/*) ;; *) marks="${marks:+$marks;}mise の Python（${home}）" ;; esac
    echo "$listed" | awk -v n="$name" '$1==n && /\[required: ==/{found=1} END{exit !found}' && marks="${marks:+$marks;}== 固定"
    read -r best pub cross crosspub <<< "$(pypi_candidate "$name" "$cur")"
    best=$(undash "$best") pub=$(undash "$pub") cross=$(undash "$cross") crosspub=$(undash "$crosspub")
    [ -s "$OUT/pypi-$name.txt" ] || { err "$name: PyPI が取れない"; marks="${marks:+$marks;}公開時刻不明"; }
    [ -n "$cross" ] && row uv-tool "$name" "$cur" "$cross" "$crosspub" "$(hours_since "$crosspub")" "pypi:$name" "${marks:+$marks;}メジャー跨ぎ"
    if [ -z "$best" ]; then
      # 壊れた tool と mise の Python の tool は、版が同じでも入れ直しの候補にする。
      if [ -n "$marks" ] && echo "$marks" | grep -qE '壊れている|mise の Python'; then
        row uv-tool "$name" "$cur" "$cur" "" "" "pypi:$name" "$marks"
      elif [ -z "$cross" ] || [ -n "$marks" ]; then
        row uv-tool "$name" "$cur" "" "" "" "pypi:$name" "$marks"
      fi
    else
      row uv-tool "$name" "$cur" "$best" "$pub" "$(hours_since "$pub")" "pypi:$name" "$marks"
    fi
  done
  local pyver
  pyver=$(bash "$SCRIPTS/uv-python-minor.sh" 2>/dev/null) || pyver="（uv 管理の安定版の Python が無い）"
  echo "$pyver" > "$OUT/pyver"
  command uv python find "$pyver" --managed-python > "$OUT/pyver-find.txt" 2>&1 || true
}

collect_mise_self() {
  local path cur line tag pub
  path=$(command -v mise)
  if command -v brew >/dev/null && case "$path" in "$(brew --prefix)"/*) true ;; *) false ;; esac; then
    row mise-self mise "" "" "" "" jdx/mise "brew 管理（brew の流れで扱う）"
    return
  fi
  cur=$(mise --version | awk '{print $1}')
  bash "$SCRIPTS/gh-releases.sh" jdx/mise > "$OUT/mise-releases.txt" || { err "mise: Release が取れない"; return; }
  line=$(newest_old < "$OUT/mise-releases.txt")
  read -r tag pub _ <<< "$line"
  if [ -z "$line" ] || ! ver_lt "$cur" "${tag#v}"; then row mise-self mise "$cur" "" "" "" jdx/mise ""; return; fi
  row mise-self mise "$cur" "${tag#v}" "$pub" "$(hours_since "$pub")" jdx/mise ""
}

mise_repo() {
  local name=$1 backend
  backend=$(mise tool "$name" --json 2>/dev/null | jq -r '.backend // empty')
  case "$backend" in
    aqua:*|github:*|ubi:*) echo "${backend#*:}" | sed -E 's/\[.*//' ;;
    pipx:*|pypi:*) echo "pypi:${backend#*:}" ;;
    npm:*) echo "npm:${backend#*:}" ;;
    go:*) echo "go:${backend#*:}" ;;
    core:node) echo nodejs/node ;;
    core:python) echo python/cpython ;;
    core:deno) echo denoland/deno ;;
    core:bun) echo oven-sh/bun ;;
    core:go) echo golang/go ;;
    core:ruby) echo ruby/ruby ;;
    core:zig) echo ziglang/zig ;;
    core:erlang) echo erlang/otp ;;
    core:elixir) echo elixir-lang/elixir ;;
    *) echo "" ;;
  esac
}

collect_mise_tools() {
  mise outdated --global --bump -J 2>/dev/null > "$OUT/mise-outdated.json" || { err "mise outdated が失敗"; return; }
  local name cur bump spec cand pub marks repo
  while IFS=$'\t' read -r -u 3 name cur bump; do
    marks=""
    if [ "$name" = gcloud ]; then spec=$name; else spec="$name@$(major_prefix "$name" "$cur")"; fi
    cand=$(mise latest "$spec" --minimum-release-age 7d 2>/dev/null)
    repo=$(mise_repo "$name")
    [ "$name" != gcloud ] && [ -n "$bump" ] && [ "$(major_prefix "$name" "$cur")" != "$(major_prefix "$name" "$bump")" ] && marks="メジャー跨ぎの $bump は対象外"
    if [ -z "$cand" ] || ! ver_lt "$cur" "$cand"; then row mise-tool "$name" "$cur" "" "" "" "$repo" "$marks"; continue; fi
    pub=$(mise ls-remote "$spec" -J 2>/dev/null | jq -r --arg v "$cand" '.[] | select(.version==$v) | .created_at // empty' | head -1)
    if [ -z "$pub" ]; then row mise-tool "$name" "$cur" "$cand" "" "" "$repo" "${marks:+$marks;}公開時刻不明"; continue; fi
    row mise-tool "$name" "$cur" "$cand" "$pub" "$(hours_since "$pub")" "$repo" "$marks"
  done 3< <(jq -r 'to_entries[] | [.key, .value.current, (.value.bump // "")] | @tsv' "$OUT/mise-outdated.json")
}

# PyPI の sdist を使う formula は url と homepage に github.com が無いことがあるので、PyPI の project_urls から探す。
pypi_repo() {
  local file=${1##*/}
  curl -sf "https://pypi.org/pypi/${file%-*}/json" |
    jq -r '.info | (.project_urls // {} | to_entries
      | map(select(.key | test("^(source( code)?|repository|repo|code|github|home ?page|home|issues?|(bug )?tracker|bug reports?|changelog)$"; "i")))
      | sort_by(.key | test("^(source|repo|code|github)"; "i") | not) | .[].value), .home_page // empty' |
    sed -nE 's#^https?://(www\.)?github\.com/([^/]+/[^/#?]+).*#\2#p' | grep -v '^sponsors/' | sed -E 's/\.git$//' | head -1
}

tap_repo() {
  case "$1" in
    homebrew/core) echo Homebrew/homebrew-core ;;
    homebrew/cask) echo Homebrew/homebrew-cask ;;
    */*) echo "${1%%/*}/homebrew-${1#*/}" ;;
  esac
}

collect_brew() {
  local d="$OUT/brew"
  if [ ! -e "$d/done" ]; then err "brew: brew-collect.sh が最後まで終わっていない（brew の行は出さない。brew-collect.sh のエラーを直してやり直す）"; return; fi
  local name tap path ver url home sha pub kind cur up marks
  : > "$d/rows.tsv"
  while IFS=$'\t' read -r -u 3 name tap path ver url home sha; do
    pub=$(gh api "repos/$(tap_repo "$tap")/commits?path=$path&per_page=1" --jq '.[0].commit.committer.date' 2>/dev/null)
    if [ -n "$sha" ]; then kind=brew-cask
    elif grep -qxF "$name" "$d/onreq.txt"; then kind=brew-formula
    else kind=brew-dep; fi
    # info の版は revision（_1）を含まないので、cur と候補の版は outdated の値を使う。
    # 同じ名前の formula と cask があるので、outdated も種類の側だけを引く。deps.tsv は formula の分しか無い。
    local entry list=formulae
    [ -z "$sha" ] || list=casks
    entry=$(jq -c --arg n "$name" --arg s "${name##*/}" --arg list "$list" 'first(.[$list][] | select(.name==$n or .name==$s))' "$d/outdated.json")
    ver=$(jq -r '.current_version // empty' <<< "$entry")
    # 複数のバージョンが入っていると tag を引けないので、dry-run が上げる元として出したもの、無ければ一番新しいものにする。
    cur=""
    [ -n "$sha" ] || cur=$(awk -F'\t' -v n="$name" '$2==n && $3!="-"{print $3; exit}' "$d/deps.tsv")
    [ -n "$cur" ] || cur=$(jq -r '.installed_versions[]?' <<< "$entry" | sort -V | tail -1)
    up=$(printf '%s\n%s\n' "$url" "$home" | sed -nE 's#.*github\.com/([^/]+/[^/#?]+).*#\1#p' | sed -E 's/\.git$//' | head -1)
    marks=""
    [ "$tap" = homebrew/core ] || [ "$kind" = brew-cask ] || marks="第三者 tap"
    if [ -z "$ver" ] && [ -z "$sha" ]; then
      ver=$(awk -F'\t' -v n="$name" '$2==n && $3=="-"{print $4; exit}' "$d/deps.tsv")
      marks="${marks:+$marks;}新しく入る"
    fi
    if [ -z "$up" ]; then
      case "$url" in https://files.pythonhosted.org/*) up=$(pypi_repo "$url") ;; esac
    fi
    grep -qxF "${name##*/}" "$d/vulnerable.txt" 2>/dev/null && marks="${marks:+$marks;}現行版に既知の脆弱性（OSV）"
    [ "$sha" = "sha256=no_check" ] && marks="${marks:+$marks;}sha256 :no_check"
    if [ -n "$cur" ] && [ "$(major_prefix "$name" "${cur%%_*}")" != "$(major_prefix "$name" "${ver%%_*}")" ]; then
      if [ "$kind" = brew-dep ]; then marks="${marks:+$marks;}依存のメジャー跨ぎ"; else marks="${marks:+$marks;}メジャー跨ぎ"; fi
    fi
    [ "$(rev_base "$cur")" = "$(rev_base "$ver")" ] && marks="${marks:+$marks;}revision だけ"
    if [ -z "$pub" ]; then marks="${marks:+$marks;}公開時刻不明"
    elif [ "$tap" = homebrew/core ] && [ "$kind" != brew-cask ] && ! is_old "$pub"; then marks="${marks:+$marks;}168 時間未満"
    fi
    row "$kind" "$name" "$cur" "$ver" "$pub" "$( [ -n "$pub" ] && hours_since "$pub")" "$up" "$marks" >> "$d/rows.tsv"
  done 3< "$d/info.tsv"
  # 親に付ける印。homebrew/core の依存の新しさは見送りの理由にしないので、第三者 tap と公開時刻不明の依存と分ける。
  local young core_young unknown dm together
  while IFS=$'\t' read -r -u 3 kind name cur ver pub h up marks; do
    marks=$(undash "$marks"); pub=$(undash "$pub"); h=$(undash "$h"); up=$(undash "$up"); cur=$(undash "$cur")
    if [ "$kind" = brew-formula ]; then
      young="" core_young="" unknown=""
      while read -r dep; do
        dm=$(awk -F'\t' -v n="$dep" '$2==n && ($6=="-" || $6+0 < 168){print ($6=="-" ? "unknown" : $8~/第三者 tap/ ? "tap" : "core")" "n"("$6"h)"}' "$d/rows.tsv")
        case "$dm" in
          "core "*) core_young="${core_young:+$core_young,}${dm#core }" ;;
          "tap "*) young="${young:+$young,}${dm#tap }" ;;
          "unknown "*) unknown="${unknown:+$unknown,}${dm#unknown }" ;;
        esac
      done < <(awk -F'\t' -v p="$name" '$1==p{print $2}' "$d/deps.tsv")
      [ -n "$unknown" ] && marks="${marks:+$marks;}公開時刻不明の依存: $unknown"
      [ -n "$young" ] && marks="${marks:+$marks;}依存が 168 時間未満: $young"
      [ -n "$core_young" ] && marks="${marks:+$marks;}core の依存が 168 時間未満: $core_young"
      together=$(awk -F'\t' -v p="$name" '$1==p{print $2}' "$d/deps.tsv" | paste -sd, -)
      [ -n "$together" ] && marks="${marks:+$marks;}一緒に上がる: $together"
    fi
    row "$kind" "$name" "$cur" "$ver" "$pub" "$h" "$up" "$marks"
  done 3< "$d/rows.tsv"
}

collect_gh_ext() {
  local d name repo cur line tag pub assets marks head def cand ts status
  for d in ~/.local/share/gh/extensions/gh-*; do
    [ -e "$d" ] || continue
    name=$(basename "$d")
    if [ -L "$d" ]; then continue; fi
    if [ -f "$d/manifest.yml" ]; then
      repo="$(sed -nE 's/^owner: *//p' "$d/manifest.yml")/$(sed -nE 's/^name: *//p' "$d/manifest.yml")"
      cur=$(sed -nE 's/^tag: *//p' "$d/manifest.yml")
      marks=""
      bash "$SCRIPTS/gh-releases.sh" "$repo" "$PLAT" > "$OUT/ghext-$name.txt" || { err "$name: Release が取れない"; continue; }
      line=$(newest_old asset < "$OUT/ghext-$name.txt")
      if [ -z "$line" ] && [ "$PLAT" = darwin-arm64 ]; then
        bash "$SCRIPTS/gh-releases.sh" "$repo" darwin-amd64 > "$OUT/ghext-$name.txt"
        line=$(newest_old asset < "$OUT/ghext-$name.txt")
        [ -n "$line" ] && marks="Rosetta"
      fi
      read -r tag pub assets <<< "$line"
      if [ -z "$line" ] || ! ver_lt "${cur#v}" "${tag#v}"; then row gh-ext-precompiled "$name" "$cur" "" "" "" "$repo" "$marks"; continue; fi
      [ "$(major_prefix x "${cur#v}")" != "$(major_prefix x "${tag#v}")" ] && marks="${marks:+$marks;}メジャー跨ぎ"
      row gh-ext-precompiled "$name" "$cur" "$tag" "$pub" "$(hours_since "$pub")" "$repo" "${marks:+$marks;}asset=$assets"
    elif [ -d "$d/.git" ]; then
      repo=$(git -C "$d" remote get-url origin | sed -E 's#.*github\.com[:/]##; s/\.git$//')
      head=$(git -C "$d" rev-parse HEAD)
      def=$(git -C "$d" symbolic-ref --short refs/remotes/origin/HEAD | sed 's#^origin/##')
      read -r cand ts _ <<< "$(bash "$SCRIPTS/activity-tip.sh" "$repo" "$def" "$C")"
      marks=""
      [ -n "$(bash "$SCRIPTS/gh-releases.sh" "$repo" "$PLAT" | head -1 | awk '{print $3}')" ] && marks="種類が変わる"
      if [ -z "$cand" ]; then row gh-ext-script "$name" "$head" "" "" "" "$repo" "${marks:+$marks;}公開時刻不明"; continue; fi
      status=$(bash "$SCRIPTS/tip-status.sh" "$repo" "$head" "$cand") || status="前後を判定できない（止めて報告）"
      case "$status" in
        候補なし) row gh-ext-script "$name" "$head" "" "" "" "$repo" "$marks"; continue ;;
        候補あり) ;;
        *) marks="${marks:+$marks;}$status" ;;
      esac
      row gh-ext-script "$name" "$head" "$cand" "$ts" "$(hours_since "$ts")" "$repo" "$marks"
    else
      err "$name: 種類が分からない（install の残りなど）"
    fi
  done
}

collect_zeno() {
  local Z=~/.local/share/zeno base head cand ts status marks=""
  [ -d "$Z/.git" ] || return
  base=$(git -C ~/dotfiles show origin/main:install.sh | sed -nE 's/^ZENO_COMMIT="([0-9a-f]{40})"$/\1/p')
  git -C "$Z" fetch --quiet origin main || { err "zeno: fetch が失敗"; return; }
  [ "$(git -C "$Z" rev-parse --is-shallow-repository)" = true ] && git -C "$Z" fetch --quiet --unshallow origin
  head=$(git -C "$Z" rev-parse HEAD)
  [ "$head" != "$base" ] && marks="ずれ（HEAD=${head:0:8}）"
  read -r cand ts _ <<< "$(bash "$SCRIPTS/activity-tip.sh" yuki-yano/zeno.zsh main "$C")"
  if [ -z "$cand" ]; then
    if [ "$base" = "$(git -C "$Z" rev-parse origin/main)" ]; then row zeno zeno.zsh "$base" "" "" "" yuki-yano/zeno.zsh "$marks"
    else row zeno zeno.zsh "$base" "" "" "" yuki-yano/zeno.zsh "${marks:+$marks;}公開時刻不明"; fi
    return
  fi
  if ! git -C "$Z" merge-base --is-ancestor "$cand" origin/main; then marks="${marks:+$marks;}上流の main に載っていない（force push。止めて報告）"
  else
    status=$(bash "$SCRIPTS/tip-status.sh" yuki-yano/zeno.zsh "$base" "$cand") || status="前後を判定できない（止めて報告）"
    case "$status" in
      候補なし) row zeno zeno.zsh "$base" "" "" "" yuki-yano/zeno.zsh "$marks"; return ;;
      候補あり) ;;
      *) marks="${marks:+$marks;}$status" ;;
    esac
  fi
  row zeno zeno.zsh "$base" "$cand" "$ts" "$(hours_since "$ts")" yuki-yano/zeno.zsh "$marks"
}

pin_row() {
  local name=$1 cur=${2#v} repo=$3 cur_sha=${4:-} best pub cross marks="" tag sha date
  [ -n "$cur" ] || { err "$name: 固定したバージョンを読めない"; return; }
  bash "$SCRIPTS/gh-releases.sh" "$repo" > "$OUT/pin-releases.txt" || { err "$name: Release が取れない"; return; }
  read -r best pub cross _ <<< "$(sed -nE 's/^v?([0-9]+(\.[0-9]+)*) /\1 /p' "$OUT/pin-releases.txt" | pick_candidate "$name" "$cur")"
  best=$(undash "$best") pub=$(undash "$pub") cross=$(undash "$cross")
  [ -n "$cross" ] && marks="メジャー跨ぎの $cross は対象外"
  if [ -n "$cur_sha" ] && [ -n "$best" ]; then
    tag=$(awk -v v="$best" '$1==v || $1=="v"v{print $1; exit}' "$OUT/pin-releases.txt")
    read -r sha date <<< "$(gh api "repos/$repo/commits/$tag" --jq '"\(.sha) \(.commit.committer.date)"' 2>/dev/null)"
    [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { err "$name: $tag の SHA が取れない"; return; }
    marks="${marks:+$marks;}今の SHA=$cur_sha;候補の SHA=$sha"
    # Release の公開日は tag を付け替えても変わらない。
    [[ "$date" > "$pub" ]] && marks="$marks;tag の commit が Release より後（付け替えの疑い。止めて報告）"
  fi
  row pin "$name" "$cur" "$best" "$pub" "$( [ -n "$pub" ] && hours_since "$pub")" "$repo" "$marks"
}

# mise の外で固定したバージョン。zeno と同じく本体の origin/main から読む。
collect_pins() {
  local at="origin/main" uses action ver sha
  pin_row pin:gitleaks "$(git -C ~/dotfiles show "$at:.github/workflows/gitleaks.yml" | sed -nE 's/^ *GITLEAKS_VERSION: *([0-9.]+).*/\1/p')" gitleaks/gitleaks
  pin_row pin:nvim "$(git -C ~/dotfiles show "$at:install.sh" | sed -nE 's/^ *NVIM_VERSION="([0-9.]+)".*/\1/p')" neovim/neovim
  pin_row pin:safe-chain "$(git -C ~/dotfiles show "$at:README.md" | sed -nE 's#.*safe-chain/releases/download/([0-9.]+)/.*#\1#p' | head -1)" AikidoSec/safe-chain
  uses=$(git -C ~/dotfiles grep -h -E '^[ -]*uses: ' "$at" -- .github/workflows) || { err "GitHub Actions の uses: を読めない"; return; }
  while read -r -u 3 action ver sha; do
    if [ "$ver" = - ]; then err "$action: SHA とバージョンのコメントで固定されていない"; continue; fi
    pin_row "pin:$action" "$ver" "$(cut -d/ -f1,2 <<< "$action")" "$sha"
  done 3< <(sed -E -e 's/^[ -]*uses: *//' -e '/^\.\//d' <<< "$uses" |
    sed -E -e 's/^([^@ ]+)@([0-9a-f]{40}) *# *(v?[0-9.]+).*/\1 \3 \2/' -e t -e 's/^([^@ ]+).*/\1 - -/' | sort -u)
}

{
  collect_uv_self
  collect_uv_tools
  collect_mise_self
  collect_mise_tools
  collect_brew
  collect_gh_ext
  collect_zeno
  collect_pins
} >> "$TSV"

echo "基準時刻: $(base_time)（168 時間前: ${C}）"
echo "uv tool の Python の minor: $(cat "$OUT/pyver" 2>/dev/null)（find: $(head -1 "$OUT/pyver-find.txt" 2>/dev/null)）"
echo
echo "## 候補（cand が空でない行）"
printf 'kind\tname\tcur\tcand\tpublished\thours\trepo\tmarks\n'
awk -F'\t' '$4!="-"' "$TSV"
echo
echo "## 候補なし: $(awk -F'\t' '$4=="-"{print $2}' "$TSV" | paste -sd' ' -)"
awk -F'\t' '$4=="-" && $8!="-"{print "  " $2 ": " $8}' "$TSV"
if [ -s "$ERR" ]; then echo; echo "## 失敗"; cat "$ERR"; fi
echo
echo "出力: $TSV"
