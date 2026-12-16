# shellcheck shell=bash
# mise の shim は未 trust の mise.toml の下で exit 1 になるので使わない。見つからなければ jq の呼び出しを非 0 にして fail-closed を保つ
_usable_jq() {
  case $1 in /*) ;; *) return 1 ;; esac
  case $1 in */mise/shims/*) return 1 ;; esac
  [ -f "$1" ] && [ -x "$1" ]
}
_find_jq() {
  local d p
  local -a dirs
  if _usable_jq "${1:-/usr/bin/jq}"; then printf '%s\n' "${1:-/usr/bin/jq}"; return 0; fi
  IFS=: read -ra dirs <<<"$PATH"
  for d in ${dirs[@]+"${dirs[@]}"}; do
    if _usable_jq "$d/jq"; then printf '%s\n' "$d/jq"; return 0; fi
  done
  # 最後の手段。trust 済みの / で引けば、cwd の mise.toml に左右されずに実体のパスが返る。stdin は hook の入力なので渡さない
  p=$(cd / && mise which jq </dev/null 2>/dev/null) || return 1
  if _usable_jq "$p"; then printf '%s\n' "$p"; return 0; fi
  return 1
}
JQ_BIN=$(_find_jq) || JQ_BIN=
jq() {
  [ -n "$JQ_BIN" ] || { echo "jq missing" >&2; return 127; }
  "$JQ_BIN" "$@"
}

# 引用や commit message に出てくるだけのコマンド名で止めないよう、区切りの後の先頭だけを見る
command_segments() {
  printf '%s\n' "$1" | tr ';&|' '\n\n\n' | sed -E 's/^[[:space:]({]+//'
}

deny() {
  jq -nc --arg r "$1" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
}

# marker <name> <key>: 印のパスを MARKER に入れ、30 分以内に書いた印があれば 0 を返す。
# 放置された印で後の別の実行を見直し無しに通さないよう、印は 30 分で切る
marker() {
  local dir="${TMPDIR:-/tmp}/claude-$1"
  mkdir -p "$dir"
  MARKER="$dir/$(printf '%s' "$2" | shasum | cut -c1-40)"
  [ -n "$(find "$MARKER" -mmin -30 2>/dev/null)" ]
}

# deny_once <name> <key> <reason>: 同じ key は 30 分に 1 回だけ止める。
# 通したときに印を消すと、同じ回に別の hook が止めてコマンドが実行されなかった場合に次の回でまた止め、
# hook 同士が交互に止め続ける。そのため印は期限まで残す
deny_once() {
  if marker "$1" "$2"; then return 0; fi
  : >"$MARKER"
  deny "$3"
}
