#!/usr/bin/env bash
# 出力は $TMPDIR/local-tools/ に置く。sandbox の中と外で TMPDIR が違うので、3 本とも sandbox の外（excludedCommands）で動かす前提。

OUT="${TMPDIR%/}/local-tools"
SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# sandbox の中では gh の認証情報が読めず、TMPDIR も別の場所になる。
# 呼び出しに pipe や 2>&1 などが付くと excludedCommands に当たらず sandbox の中で走るので、gh の失敗が候補なしに化ける前に止める。
if ! gh auth status >/dev/null 2>&1; then
  echo "gh の認証が読めないので止める。sandbox の中で動いている（呼び出しに pipe、リダイレクト、変数、cd などを付けた）か、gh auth が切れている" >&2
  exit 1
fi

# mise は cwd の config も読むので、どこから呼ばれても global の config だけで候補を決める。
cd /
mkdir -p "$OUT"

# 基準時刻は collect.sh が最初に決めて残し、check.sh と表で同じ値を使う。
base_time() {
  if [ ! -s "$OUT/base-time" ]; then date -u +%Y-%m-%dT%H:%M:%SZ > "$OUT/base-time"; fi
  cat "$OUT/base-time"
}

# 基準時刻からの経過時間（小数 1 桁）。168 時間の境目を切り捨てで誤らないよう、判定は is_old で秒で比べる。
hours_since() {
  jq -rn --arg t "$1" --arg b "$(base_time)" \
    '((($b|fromdateiso8601) - ($t | sub("\\.[0-9]+(?<z>Z|[+-][0-9:]+)$"; "\(.z)") | fromdateiso8601)) / 3600 * 10 | floor) / 10'
}

is_old() {
  jq -en --arg t "$1" --arg b "$(base_time)" \
    '(($b|fromdateiso8601) - ($t | sub("\\.[0-9]+(?<z>Z|[+-][0-9:]+)$"; "\(.z)") | fromdateiso8601)) >= 168*3600' >/dev/null
}

cutoff() {
  jq -rn --arg b "$(base_time)" '($b|fromdateiso8601) - 168*3600 | todate'
}

# 版の上げ方のルールの「メジャー」。0.x は先頭の 0、python・ruby は minor まで。
major_prefix() {
  local name=$1 v=$2
  case "$name" in
    python|ruby) echo "${v%.*}" ;;
    *) echo "${v%%.*}" ;;
  esac
}

# brew の revision（`_<数字>`）だけを除いた版。`1.0_x` のような名前は別のバージョンとして残す。
rev_base() { [[ "$1" =~ ^(.*)_[0-9]+$ ]] && echo "${BASH_REMATCH[1]}" || echo "$1"; }

ver_lt() {
  [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" = "$1" ]
}

# IFS=$'\t' の read は空の列を詰めてしまうので、空の列は「-」で書き、読む側の undash で空に戻す。
row() {
  local a out=""
  for a in "$@"; do out+="${a:--}"$'\t'; done
  printf '%s\n' "${out%$'\t'}"
}

undash() { [ "$1" = - ] && echo "" || echo "$1"; }
