#!/bin/bash
# PreToolUse hook: 危険なコマンドを実行前にブロック
# Claude Code の PreToolUse イベントで呼び出される
# stdin: {"tool_name": "Bash", "tool_input": {"command": "..."}}
# stdout: {"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": "..."}} でブロック
# fail-closed 方針: 起動できない・jq が無い・時間切れは、settings.json の onFailure: "block" で止める。
#   黙って allow すると deny が消えたことに誰も気づけないため。
#   set -euo pipefail は使わない。onFailure: "block" の下では helper の非 0 (grep の不一致など) が全コマンドを止める

# jq が無い・入力を parse できないと TOOL_NAME が空になり素通りするので、非 0 で抜けて onFailure で止める
. "$(dirname "$0")/lib-hook-common.sh"
[ -n "$JQ_BIN" ] || { echo "jq missing" >&2; exit 1; }

# 末尾の改行を $(...) に落とされないよう x を付けて読み、外す
INPUT=$(cat; printf x)
INPUT=${INPUT%x}

# 変数の中身を渡す echo は、xpg_echo や POSIX モード (POSIXLY_CORRECT=1 の bash 3.2) で
# `\n` `\c` を解釈して JSON やコマンド文字列を変える。このファイルでは printf '%s' を使う
if ! TOOL_NAME=$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null); then
  # mktemp -d は 0700 で、名前を推測して置かれた symlink をたどらない
  _DUMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/claude-hook-invalid-input-$(date +%Y%m%dT%H%M%S)-XXXXXX" 2>/dev/null)
  # 巨大な入力で 2 回目の jq が timeout に当たっても入力が残るよう、jq より先に書く
  _SAVED=0
  [ -n "$_DUMP_DIR" ] && printf '%s' "$INPUT" >"$_DUMP_DIR/input.json" 2>/dev/null && _SAVED=1
  _JQ_ERR=$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>&1 >/dev/null | head -n 1)
  if [ "$_SAVED" = 1 ]; then
    printf '%s\n' "$_JQ_ERR" >"$_DUMP_DIR/jq-error.txt" 2>/dev/null
    printf 'invalid hook input: saved to %s/input.json (%s)\n' "$_DUMP_DIR" "$_JQ_ERR" >&2
  else
    printf 'invalid hook input: could not save input (%s)\n' "$_JQ_ERR" >&2
  fi
  exit 1
fi
[ -n "$TOOL_NAME" ] || { echo "invalid hook input" >&2; exit 1; }

# Bash ツールのみ対象
if [ "$TOOL_NAME" != "Bash" ]; then
  exit 0
fi

if ! COMMAND=$(printf '%s' "$INPUT" | jq -r '.tool_input | if type == "object" then (.command | if . == null then "" elif type == "string" then . else error("command is not a string") end) else error("tool_input is not an object") end' 2>/dev/null); then
  echo "invalid hook input: tool_input.command is not a string" >&2
  exit 1
fi
# rule 15 の前置きを外してから検査する。残すと rule 13 が gh などのつなぎに数える。
# jq はキーが入力にあるときだけ実行する (全 Bash の hot path なので)
_UNSANDBOXED=0
_UNSANDBOXED_PREFIX='sh -c : unsandboxed;'
_PREFIXED=0
if [[ "$INPUT" == *'"dangerouslyDisableSandbox"'* ]]; then
  _flag=$(printf '%s' "$INPUT" | jq -r '.tool_input.dangerouslyDisableSandbox // false') ||
    { echo "invalid hook input: cannot read dangerouslyDisableSandbox" >&2; exit 1; }
  if [ "$_flag" = true ]; then
    _UNSANDBOXED=1
    case "$COMMAND" in "$_UNSANDBOXED_PREFIX"*) _PREFIXED=1; COMMAND=${COMMAND#"$_UNSANDBOXED_PREFIX"} ;; esac
  fi
fi
_ORIG_COMMAND=$COMMAND
_NOTE_HD=0
_NOTE_SUBST=0
_STRIPPED=""

# 空コマンドは早期 allow
[ -z "$COMMAND" ] && exit 0

# 実行されないテキスト領域を検査対象から落とす (改行正規化より先に行う)。
# rule は文字列の pattern match なので、PR 本文や commit message に引用しただけの
# `.env` や鍵のファイル名まで拾う。実害ゼロの deny はゲートへの信頼を下げ迂回を誘発する。
#
# 除去してよいのは bash の意味論から「実行されない」と証明できる形だけ。迷う入力は
# 必ず「除去しない = 検査する」側 (fail-closed) に倒す。逆に倒すと silent allow になる。
# アルゴリズムと過去の bypass 実例は ~/dotfiles/.claude/rules/pretooluse-validator.md

# bash 3.2 は `[...]` を含む置換が、長い値だと 8,000 文字で数十秒かかり hook の timeout を超える
# (リテラルの置換も、マッチが数千個あると同じ)。_SHORT 文字を超える値は tr に渡し、結果を _OUT に入れる。
# tr が失敗すると値が空になって allow に倒れるので exit する。$(...) の中で呼ぶ関数の呼び出し元は、
# _TOOL_FAILED を受けて exit 1 する。LC_ALL=C は、消す文字が ASCII だけなので結果が変わらない
_SHORT=256
# bash 4 以上は置換が速く、語や行ごとに tr を起動するほうが長い入力で timeout に近づく
[ "${BASH_VERSINFO[0]}" -ge 4 ] && _SHORT=4096
_TOOL_FAILED=70
_tool_failed() { echo "tr failed" >&2; exit "$_TOOL_FAILED"; }
_tr() {
  _OUT=$(printf '%s' "$1" | LC_ALL=C tr "${@:2}" && printf x) || _tool_failed
  _OUT=${_OUT%x}
}
_unquote() {
  if [ "${#1}" -le "$_SHORT" ]; then _OUT=${1//[\'\"\\]/}; else _tr "$1" -d "'\"\\\\"; fi
}
_strip_quotes() {
  if [ "${#1}" -le "$_SHORT" ]; then _OUT=${1//[\'\"]/}; else _tr "$1" -d "'\""; fi
}

# double quote 内 / unquoted heredoc 本文で実行を起こせるのは `...` / $(...) / ${ ...; }
# の 3 形式だけ。$var は展開されるだけでコマンドとして再パースされない。
_is_inert_text() {
  case "$1" in
    *'`'* | *'$('* | *'${'*) return 1 ;;
  esac
  return 0
}

# 先頭の (^|[^<]) は herestring `<<<` を heredoc と誤認しないための除外
_HEREDOC_START_RE='(^|[^<])<<-?[[:space:]]*([^[:space:]<;|&()]+)'

# 本文を実行しないと分かっている消費者。blocklist だと列挙漏れがそのまま silent allow に
# なる (`ssh host <<EOF` は本文をリモートシェルが実行するが `sh` に一致しない)。
_HEREDOC_SAFE_CONSUMER_RE='^[[:space:]]*(cat|tee|git|gh)([[:space:]]|$)'

# 本文を捨ててよいか。判定は先頭語だけを見る (行全体だと
# `cat > shell/zsh/x.zsh <<'EOF'` のリダイレクト先パスを消費者と誤認する)。
_heredoc_consumer_is_safe() {
  local chunk rest seg
  # `;` `&` で区切り、`<<` を含む chunk を選ぶ (heredoc はその command に属する)
  rest=${1//&/;}
  while :; do
    chunk=${rest%%;*}
    case "$chunk" in *'<<'*) break ;; esac
    [ "$chunk" = "$rest" ] && return 1
    rest=${rest#*;}
  done
  chunk=${chunk%"${chunk##*[![:space:]]}"}
  # 行末が `|` / `\` だと pipeline の残りが次行にあり判断できない
  case "$chunk" in
    *'|' | *'\') return 1 ;;
  esac
  # pipeline の全 segment が安全であることを要求する (`cat <<'EOF' | sh` を弾く)
  while :; do
    seg=${chunk%%|*}
    [[ "$seg" =~ $_HEREDOC_SAFE_CONSUMER_RE ]] || return 1
    [ "$seg" = "$chunk" ] && break
    chunk=${chunk#*|}
  done
  return 0
}

# heredoc 本文を除去する。宣言行は実コマンドなので残す。
# 戻り値は「完全に除去済み」か「入力そのまま」の 2 状態だけ。
_strip_heredoc_bodies() {
  local line trimmed delim="" quoted=0 body="" out=""
  while IFS= read -r line || [ -n "$line" ]; do
    if [ -n "$delim" ]; then
      # 終端判定は前後の空白を落として比較する (`<<-` のタブ字下げに対応)
      trimmed="${line#"${line%%[![:space:]]*}"}"
      trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
      if [ "$trimmed" = "$delim" ]; then
        # quoted はリテラル。unquoted は展開されるので実行経路が無いときだけ捨てる
        if [ "$quoted" != "1" ] && ! _is_inert_text "$body"; then
          out+="$body"
          _NOTE_SUBST=1
        fi
        delim=""
        body=""
      else
        body+="$line"$'\n'
      fi
      continue
    fi
    out+="$line"$'\n'
    if [[ "$line" =~ $_HEREDOC_START_RE ]]; then
      # delim を先に確定させる (_heredoc_consumer_is_safe も [[ =~ ]] で BASH_REMATCH を潰す)
      delim="${BASH_REMATCH[2]}"
      _heredoc_consumer_is_safe "$line" || { delim=""; _NOTE_HD=1; continue; }
      # `<<\EOF` も bash では quoted で終端は `EOF`。`\` を剥がさないと終端が一致しない
      case "$delim" in
        *\'* | *\"* | *\\*) quoted=1 ;;
        *) quoted=0 ;;
      esac
      delim="${delim//\'/}"
      delim="${delim//\"/}"
      delim="${delim//\\/}"
      body=""
    fi
  done <<< "$1"
  # fail-safe: 終端が見つからなければ heredoc の誤認 (`cat "a << b"` 等)。除去結果を
  # 捨てて入力を返す。素通りさせると捨てた行に隠れた実コマンドが allow される。
  [ -n "$delim" ] && { _STRIPPED=$1; _NOTE_HD=1; return; }
  _STRIPPED=$out
}

# guard: `<<` が無ければループごと飛ばす (見逃しても検査側に倒れるので穴は開かない)
case "$COMMAND" in
  *'<<'*) _strip_heredoc_bodies "$COMMAND"; COMMAND=$_STRIPPED ;;
esac

# message / body 系フラグの引用符付き値を空にする。
# 引用符の無い値は残す (検査する側に倒れる)。`bash -c "..."` の -c は対象外なので、
# インタプリタに渡す文字列は検査される。
_MSG_FLAG_VALUE_RE="((^|[[:space:]])(-m|-b|-t|--message|--body|--title|--notes|--description)([[:space:]]+|=))('[^']*'|\"[^\"]*\")"

# 除去は値が属する segment の先頭語が git / gh のときだけ。フラグ名だけでは値が不活性か
# 決まらない (`ssh h -t "cmd"` はリモートで実行、`curl -b "..."` は cookie)。
_SEGMENT_LEADER_RE='^[[:space:]]*(git|gh)([[:space:]]|$)'
# 改行もコマンド区切りなので segment 境界に含める
_SEGMENT_SEP_CLASS=$'\n|;&`'
_split_segments() {
  if [ "${#1}" -le "$_SHORT" ]; then
    _OUT=${1//[$_SEGMENT_SEP_CLASS()]/$'\n'}
  else
    _tr "$1" "$_SEGMENT_SEP_CLASS()" '\n\n\n\n\n\n\n'
  fi
}

# 値の中に区切り文字が入りうる (`--body "a && b"`) ので、先に値を見つけてから
# 手前のテキストで segment の先頭語を判定する。
_strip_flag_values() {
  local rest=$1 out="" full head val pre ctx
  while [[ "$rest" =~ $_MSG_FLAG_VALUE_RE ]]; do
    full=${BASH_REMATCH[0]}
    head=${BASH_REMATCH[1]}
    val=${BASH_REMATCH[5]}
    pre=${rest%%"$full"*}
    rest=${rest#*"$full"}
    ctx="$out$pre"
    if [ "${#ctx}" -le "$_SHORT" ]; then
      ctx=${ctx##*[$_SEGMENT_SEP_CLASS]}
    else
      # x は ctx が区切りで終わるときに、空の最後の segment を tail に残すため
      ctx=$(set -o pipefail; printf '%sx' "$ctx" | LC_ALL=C tr "$_SEGMENT_SEP_CLASS" '\n\n\n\n\n' | tail -n 1) || _tool_failed
      ctx=${ctx%x}
    fi
    if [[ "$ctx" =~ $_SEGMENT_LEADER_RE ]]; then
      case "$val" in
        \'*) out+="$pre$head''" ;;
        *) if _is_inert_text "$val"; then out+="$pre$head\"\""; else out+="$pre$full"; _NOTE_SUBST=1; fi ;;
      esac
    else
      out+="$pre$full"
    fi
  done
  _STRIPPED=$out$rest
}

# guard: 引用符付きの message 系フラグを含まないコマンドは丸ごと飛ばす
if [[ "$COMMAND" =~ $_MSG_FLAG_VALUE_RE ]]; then
  _strip_flag_values "$COMMAND"
  COMMAND=$_STRIPPED
fi

# 改行 (bash line continuation `\<nl>` 等) を空白に正規化する。
# rule 12 は語の並びを読むので、行継続だけをつなぎ、コマンドの区切りの改行は残した形を使う
_COMMAND_LINES=${COMMAND//$'\\\n'/ }
_tr "$COMMAND" '\n' ' '
COMMAND=$_OUT

# 引用符・heredoc の中の literal が当たったときだけ、なぜ検査されたかと書き方を足す
_reason_with_note() {
  local reason=$1
  [ "$_NOTE_HD" = 1 ] && reason="$reason python3 - や ssh など cat/tee/git/gh 以外の heredoc は本文も検査されます。実行しない文字列として引くだけなら cat <<'EOF' で書いてください。"
  [ "$_NOTE_SUBST" = 1 ] && reason="$reason git/gh のダブルクォートの値と引用しない heredoc の本文は、\` \$( \${ を含むと検査されます。シングルクォートか <<'EOF' で書いてください。"
  printf '%s' "$reason"
}

# deny 出力ヘルパ: 現行 Claude Code hook 契約 (hookSpecificOutput.permissionDecision) に準拠
_emit_json() {
  local out
  if ! out=$(jq -n --arg reason "$2" --arg decision "$1" '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: $decision,
      permissionDecisionReason: $reason
    }
  }') || [ -z "$out" ]; then
    echo "jq failed to build the $1 output" >&2
    exit 1
  fi
  printf '%s\n' "$out"
}

deny() {
  _emit_json deny "$(_reason_with_note "$1")"
  exit 0
}

# ask は理由を記録するだけで、出力は末尾の _emit_ask でまとめて行う (最初の理由を使う)。
# ここで exit すると、前の ask の規則が後ろの deny の規則を ask に格下げする
_ASK_REASON=""
ask() {
  [ -n "$_ASK_REASON" ] || _ASK_REASON=$(_reason_with_note "$1")
}

_emit_ask() {
  _emit_json ask "$_ASK_REASON"
}

# 設計原則:
# - segment 境界 ([^|;&`]*) を挟むことで、globaloption や `cd && sed -i` のような連結を吸収しつつ
#   `git status && git push origin main` のような cross-segment 混同を防ぐ
# - flag 検知は「行頭または空白の直後」を要求する ((^|[[:space:]])-...)。これがないと path 内の
#   `/var/log-final/` の `-f` を flag と誤認する false positive が発生する
_cmd_grep() { printf '%s\n' "$COMMAND" | grep -qE "$1"; }

# 4. 破壊的な削除を確認 (ask)
# - deny ではなく ask にするのは、ユーザー承認という逃げ道がないとエージェントが迂回コマンドを
#   探すため
# - git branch -D は止めない。消した commit は、削除のときに出力される SHA から戻せる (ブランチの reflog は一緒に消える)
# - git update-ref -d は refs/stash も消せて、stash drop の ask の迂回になる
if _cmd_grep '\bgit\b[^|;&`]*\bupdate-ref\b[^|;&`]*((^|[[:space:]])-[a-zA-Z]*d[a-zA-Z]*\b|--delete\b)'; then
  ask "git update-ref -d は ref (branch / tag / refs/stash) を直接削除します。対象 ref を確認の上で承認してください。"
fi

# worktree remove --force が捨てる未コミット変更は reflog に残らない
if _cmd_grep '\bgit\b[^|;&`]*\bworktree\b[^|;&`]*\bremove\b[^|;&`]*((^|[[:space:]])-[a-zA-Z]*f[a-zA-Z]*\b|--force\b)'; then
  ask "git worktree remove --force は worktree 内の未コミット変更を破棄します。reflog では復元できません。対象 worktree に未保存の作業がないか確認の上で承認してください。"
fi

# 6. sed の in-place 編集をブロック
# - `-i`, `-i.bak`, `-i ''`, `-iBAK` (GNU sed attached suffix), `--in-place` を網羅
# - パイプ内の read-only 用途 (git log | sed ...) や `sed -n 1,5p` は許可
if _cmd_grep '\b(g)?sed\b[[:space:]][^|;&`]*(-i([a-zA-Z0-9.=[:space:]]|$)|--in-place\b)'; then
  deny "sed の in-place 編集 (-i / -iSUFFIX / --in-place) の代わりに Edit ツールを使用してください。read-only な用途 (sed -n, cmd | sed ...) は許可されています。"
fi

# 7. gawk の in-place 編集をブロック
# - `gawk -i inplace` (POSIX 形式), `gawk -iinplace` (attached optarg), `gawk --include inplace|=inplace` (long) を網羅
# - read-only な awk (awk '{print}' file 等) は許可
if _cmd_grep '\b(g|n)?awk\b[[:space:]][^|;&`]*(-i[[:space:]]*inplace\b|--include([[:space:]]+|=)inplace\b)'; then
  deny "gawk -i inplace の代わりに Edit ツールを使用してください。read-only な awk は許可されています。"
fi

# 秘密ファイル系の path 検知は settings.json の Read()/Edit() ルールと対称に 2 段階で扱う:
#   鍵・証明書 (実体が必ず秘匿) は deny、機微ファイル (中身次第) は ask。
#   Read()/Edit() の deny は Bash の cat/head 等にも効くが、ask が Bash に効くかは公式に記載が無く、
#   cp/scp/base64 や grep -r には deny も効かないため、ここで具体パスを拾う。
#   対象パスの一覧は test-pretooluse-validate-command.sh の SENSITIVE_PATHS 表が正。
#   ここの regex・メッセージと settings.json はテストで表と照合されるので、追加・削除は表の 1 行から始める
#
# 設計方針 (rules 4, 6, 7 とは異なる):
# - パターンはコマンド全体に match させる ([^|;&`]* segment 境界を張らない)。
#   `cat foo && cat .env` のような後続 segment の path も拾いたいため。text-only な
#   コマンド (git commit の message、log 検索、branch 名等) は事前 bypass で除外する
# - APFS が既定で case-insensitive なので grep -Ei にする (uppercase 拡張子も検出)
# - 鍵名 `id_(rsa|ed25519|dsa|ecdsa)` を word boundary で拾う。他のツール由来
#   (`id_xmss` 等) の追加は同じ alternation に足す
# - `.env(rc)?\b` で dotenv と direnv (.envrc) の両方を拾う
# - `.(ssh|aws|kube)` は末尾なし (ls ~/.ssh) も含めて拾う。直後の引用符まで拾うのは `/` の後ろだけにする。
#   `jq '.aws'` や `rg '\.aws'` は秘密を読まない
# - `.env` と `.(ssh|aws|kube)` は名前の先頭に来たときだけ拾う。直前が英数字・`_`・`*` なら
#   別の名前の一部 (`web.env`, `public.ecr.aws/`, `.Config.Env`) か glob (`*.env`)。
#   除外を列挙で持つのは、引用符・`=`・`<`・`(` などの後ろに来る実パスを取りこぼさないため。
#   `\` は除外しない: クォートの外の `cat \.env` は bash では `.env` を読む
# - `.example`/`.template`/`.sample`/`.dist`/`.j2`/`.tpl`/`.pub` はテンプレート・
#   公開鍵として除外する (誤検知回避)
# - 具体パスのみ対象 (*key* 等の広い substring は false positive 過多のため validator では拾わない)

# rules 8/9 事前 bypass: text-only コマンド (message/log/branch 内の literal は path ではない)
# _is_inert_text を AND するのは、この bypass も「実行されないテキスト」を前提にしているため。
# 無条件だと `echo "$(cat <秘密鍵>)"` が rules 8/9 を丸ごと飛ばして allow になる。
# git diff は text-only に含めない。2 つのパスの片方が作業ツリーの外なら --no-index が無くても
# no-index で比べ、引用符で書いた --no-index も git は外して読むので、パスの引数を読めない
_skip_path_rules=0
# 許可リスト: 1 segment で、git の text-only の subcommand か echo / printf / history だけ。
# パスの引数を取る option (commit -F / blame --contents など) は git の省略形でも読まれるので、
# 危険な option 名の先頭一致を止める。読めない形は飛ばさない (rules 8/9 を通す)
_text_only_cmd() {
  local -a w
  local t sub n d
  read -r -a w <<<"$1"
  case "${w[0]:-}" in
    echo | printf | history) return 0 ;;
    git) ;;
    *) return 1 ;;
  esac
  sub=${w[1]:-}
  case "$sub" in
    commit | log | branch | tag | checkout | switch | blame | shortlog | show | remote | stash | rev-parse | cherry-pick) ;;
    *) return 1 ;;
  esac
  for t in "${w[@]:2}"; do
    case "$t" in
      "''" | '""' | --) continue ;;
      --*)
        n=${t#--}
        n=${n%%=*}
        for d in file contents template ignore-revs-file pathspec-from-file output orderfile; do
          [ "${d:0:${#n}}" = "$n" ] && return 1
        done
        [[ "$t" =~ ^--[a-zA-Z0-9=._/:@^~+,%-]*$ ]] || return 1
        ;;
      -*)
        [[ "$t" =~ ^-[a-zA-Z0-9]+$ ]] || return 1
        case "$t" in *F* | *O*) return 1 ;; esac
        case "$sub:$t" in blame:*S* | commit:*t*) return 1 ;; esac
        ;;
      /* | '~'* | ../*) return 1 ;;
      *) [[ "$t" =~ ^[a-zA-Z0-9=._/:@^~+,%-]+$ ]] || return 1 ;;
    esac
  done
  return 0
}
_one_seg=$(printf '%s' "$_COMMAND_LINES" | sed -E 's/[0-9]*>&[0-9-]?//g')
case "$_one_seg" in
  *[$'\n|;&`()<>']*) ;;
  *) _is_inert_text "$COMMAND" && _text_only_cmd "$_one_seg" && _skip_path_rules=1 ;;
esac
# テンプレート / 公開鍵の suffix は、skip しないコマンドでも語ごとに除く
# (全体に 1 つ .pub があるだけで、ほかの秘密のパスの検査まで飛ばさないため)
_PATH_RULES_CMD=$COMMAND
_SUFFIX_RE='\.(example|template|sample|dist|j2|tpl|pub)\b'
if [ "$_skip_path_rules" = "0" ]; then
  # `-F.env` のように option に値をつなげた形は、`.env` の直前が英字で名前の一部に見えるので分ける
  _spaced=$(printf '%s' "$COMMAND" | sed -E 's/(^|[[:space:]])(-[a-zA-Z]+)([.~\/])/\1\2 \3/g') ||
    { echo "sed failed" >&2; exit 1; }
  _tr "$_spaced" ' \t' '\n\n'
  # 語ごとに grep を起動すると、長いコマンドが hook の timeout を超える。1 行 1 語にして 1 回で除く
  _PATH_RULES_CMD=$(printf '%s\n' "$_OUT" | grep -vEi "$_SUFFIX_RE")
  [ $? -le 1 ] || { echo "grep failed" >&2; exit 1; }
fi

# 8. 秘密鍵・証明書ファイルへのアクセスをブロック (deny を ask より先に評価)
if [ "$_skip_path_rules" = "0" ] && printf '%s\n' "$_PATH_RULES_CMD" | grep -qEi '(\bid_(rsa|ed25519|dsa|ecdsa)\b|\.(pem|pfx|p12|jks)\b)'; then
  deny "秘密鍵・証明書ファイル (id_rsa / id_ed25519 / id_dsa / id_ecdsa / *.pem / *.pfx / *.p12 / *.jks) へのアクセスは禁止です。この種のコマンドは実行できません。どうしても必要な場合はユーザーがプロンプトで ! プレフィックスを付けて自分で実行してください。"
fi

# 9. 機微ファイルへのアクセスを確認 (ask)
_ASK_PATHS_CMD=$_PATH_RULES_CMD
# `~/.config//gh` と `~/.config/./gh` は `~/.config/gh` と同じパス
case "$_ASK_PATHS_CMD" in
  *//* | */./*) _ASK_PATHS_CMD=$(printf '%s\n' "$_ASK_PATHS_CMD" | sed -E 's#/(\.?/)+#/#g') || { echo "sed failed" >&2; exit 1; } ;;
esac
if [ "$_skip_path_rules" = "0" ] && printf '%s\n' "$_ASK_PATHS_CMD" | grep -qEi '((^|[^[:alnum:]_*])(\.env(rc)?\b|\.(ssh|aws|kube|azure|okta|gnupg|config/gh|config/gcloud)([/[:space:];]|$))|/\.(ssh|aws|kube|azure|okta|gnupg|config/gh|config/gcloud)([^[:alnum:]_.-]|$)|\b(secrets|credentials)/|\.netrc\b|\.git-credentials\b|\.vault-token\b|\.terraformrc\b|\.terraform\.d/credentials\.tfrc\.json\b|\.claude/\.(credentials|device-keys)\.json\b|\.docker/config\.json\b|\.tfvars\b|\.npmrc\b|\.yarnrc\.yml\b|\.bunfig\.toml\b|\.config/pip/pip\.conf\b|\.config/uv/uv\.toml\b)'; then
  ask "機微ファイル (.env / .envrc / ~/.ssh / ~/.aws / ~/.kube / ~/.azure / ~/.okta / ~/.gnupg / ~/.config/gh / ~/.config/gcloud 配下 / secrets・credentials ディレクトリ / .netrc / .git-credentials / .vault-token / .terraformrc / .terraform.d/credentials.tfrc.json / .claude/.credentials.json / .claude/.device-keys.json / .docker/config.json / *.tfvars / registry の認証を置く .npmrc / .yarnrc.yml / .bunfig.toml / .config/pip/pip.conf / .config/uv/uv.toml) にアクセスする可能性があります。内容を確認の上で承認してください。"
fi

# 10. find による削除を確認 (ask)
# - -delete / -exec rm / -execdir rm (/bin/rm 等のパス付きも)。-exec grep 等は許可
# - `-exec ... \;` の `;` を含むので、segment 境界から `;` を外す
# - Homebrew の findutils (gfind) と coreutils (grm) も拾う
if _cmd_grep '\bg?find\b[^|&`]*(^|[[:space:]])(-delete\b|-exec(dir)?[[:space:]]+([^[:space:]]*/)?g?rm\b)'; then
  ask "find の -delete / -exec rm はマッチしたファイルを削除します。先に -print で対象を確認の上で承認してください。"
fi

# 11. rimraf を確認 (ask)。npx / pnpm dlx 経由でも語として現れる
if _cmd_grep '\brimraf\b'; then
  ask "rimraf は rm -rf と同じ再帰削除です。対象を確認の上で承認してください。"
fi

# 12. 宛先を書かない git push を、今のブランチが既定ブランチ (main / master / develop) なら確認 (ask)
# - 宛先を書いた push (`origin main`, `HEAD:main`) は settings.json の ask が拾う。素の `git push`、
#   `git push origin`、`git push -u origin HEAD` は宛先が今のブランチで決まり、文字列に出ないのでここで読む
# - --all / --branches は今のブランチに関係なく既定ブランチも送るので、常に確認する
# - `git -C <path>` は hook 入力の cwd から順に解決する。ワーカーは worktree へ `git -C` で push するので、
#   -C 付きを一律に確認へ倒すことはしない
# - 送り先のブランチを決められない形は確認に倒す (fail-closed)。hook はコマンドの実行前の状態しか読めないので、
#   前の segment の cd や checkout は反映できない。知らない global option も同じ扱い
# - repo でないか、detached HEAD で push の設定も無いなら確認しない。宛先を書かない push はそこで失敗する
_DEFAULT_BRANCH_RE='^refs/heads/(main|master|develop)$'
_PUSH_CONFIG_RE='^push\.default (matching|upstream|tracking)|^remote\.'

# stdout: 確認が要るときの理由 (all / unknown / ブランチ名)。要らなければ何も出さない
_implicit_default_branch_push() {
  local segs seg t v i n pos implicit explicit all branch moved=0 redirect cwd=""
  local -a toks cargs g
  _split_segments "$_COMMAND_LINES"
  segs=$_OUT
  while IFS= read -r seg; do
    read -r -a toks <<<"$seg"
    n=${#toks[@]}
    [ "$n" -gt 0 ] || continue
    case "${toks[0]}" in cd | pushd | popd) moved=1; continue ;; esac
    redirect=0
    cargs=()
    i=0
    while [ "$i" -lt "$n" ]; do
      _unquote "${toks[$i]}"
      t=$_OUT
      case "$t" in
        git | */git) break ;;
        GIT_DIR=* | GIT_WORK_TREE=*) redirect=1 ;;
      esac
      i=$((i + 1))
    done
    i=$((i + 1))
    while [ "$i" -lt "$n" ]; do
      t=${toks[$i]}
      v=${toks[$((i + 1))]}
      case "$t" in
        -C)
          i=$((i + 2))
          case "$v" in
            *'$'* | *'`'*) redirect=1 ;;
            \'*[!\'] | \"*[!\"] | \' | \")
              # 空白を含む path は read -a で分かれている。閉じ引用符の語まで読み飛ばす
              redirect=1
              while [ "$i" -lt "$n" ]; do
                t=${toks[$i]}
                i=$((i + 1))
                [ "${t%"${v:0:1}"}" != "$t" ] && break
              done
              ;;
            *\\)
              # `a\ b` も同じく分かれている。`\` で終わらない語まで読み飛ばす
              redirect=1
              while [ "$i" -lt "$n" ]; do
                t=${toks[$i]}
                i=$((i + 1))
                [ "${t%\\}" = "$t" ] && break
              done
              ;;
          esac
          _strip_quotes "$v"
          v=$_OUT
          case "$v" in '~' | '~/'*) v=$HOME${v#\~} ;; esac
          cargs+=(-C "$v")
          ;;
        -c)
          case "$v" in push.* | remote.*.push=*) redirect=1 ;; esac
          i=$((i + 2))
          ;;
        -p | -P | --paginate | --no-pager | --no-optional-locks | --no-replace-objects | --no-advice) i=$((i + 1)) ;;
        -*)
          # 値を別の語で取るか分からないので、push の語まで読み飛ばす
          redirect=1
          while [ "$i" -lt "$n" ]; do
            _unquote "${toks[$i]}"
            [ "$_OUT" = push ] && break
            i=$((i + 1))
          done
          break
          ;;
        *) break ;;
      esac
    done
    [ "$i" -lt "$n" ] || continue
    _unquote "${toks[$i]}"
    case "$_OUT" in
      checkout | switch) moved=1; continue ;;
      push) ;;
      *) continue ;;
    esac
    pos=0 implicit=0 explicit=0 all=0
    i=$((i + 1))
    while [ "$i" -lt "$n" ]; do
      _strip_quotes "${toks[$i]}"
      t=$_OUT
      i=$((i + 1))
      case "$t" in
        --all | --branches) all=1 ;;
        --tags | --mirror | --delete | -d) explicit=1 ;;
        -o | --push-option | --repo | --receive-pack | --exec) i=$((i + 1)) ;;
        -*) ;;
        *[\<\>]) i=$((i + 1)) ;;
        [0-9]*[\<\>]* | [\<\>]*) ;;
        *)
          pos=$((pos + 1))
          [ "$pos" -ge 2 ] || continue
          case "$t" in HEAD | @) implicit=1 ;; *) explicit=1 ;; esac
          ;;
      esac
    done
    [ "$all" = 1 ] && { echo all; return; }
    [ "$explicit" = 1 ] && [ "$implicit" = 0 ] && continue
    [ "$moved" = 1 ] || [ "$redirect" = 1 ] && { echo unknown; return; }
    [ -n "$cwd" ] || cwd=$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)
    g=(git -C "${cwd:-$PWD}" "${cargs[@]}")
    # --short は同名の tag があると heads/main に縮めるので、完全な ref で比べる
    branch=$("${g[@]}" symbolic-ref -q HEAD 2>/dev/null)
    [[ "$branch" =~ $_DEFAULT_BRANCH_RE ]] && { printf '%s\n' "${branch#refs/heads/}"; return; }
    # detached HEAD でも、これらの設定があれば今のブランチ以外を送る
    "${g[@]}" config --get-regexp '^(push\.default|remote\..*\.push)$' 2>/dev/null |
      grep -qE "$_PUSH_CONFIG_RE" && { echo unknown; return; }
  done <<<"$segs"
}

case "$COMMAND" in
  *git*push*)
    _push_reason=$(_implicit_default_branch_push)
    [ $? -ne "$_TOOL_FAILED" ] || exit 1
    case "$_push_reason" in
      '') ;;
      all) ask "git push --all / --branches は既定ブランチ (main / master / develop) も送ります。送り先を確認の上で承認してください。" ;;
      unknown) ask "宛先を書かない git push の送り先を決められません (前に cd / checkout がある、-C を展開できない、--git-dir / GIT_DIR= や知らない global option がある、push.default や remote.*.push の設定がある)。既定ブランチ (main / master / develop) を送らないか確認の上で承認してください。" ;;
      *) ask "今のブランチは既定ブランチ ($_push_reason) です。宛先を書かない git push はこのブランチを送ります。送ってよいか確認の上で承認してください。" ;;
    esac
    ;;
esac

# 13. sandbox.excludedCommands のコマンドをほかのコマンドとつないだ Bash を deny
# - ask でなく deny にするのは、ダイアログを出さずにエージェントへやり直させるため
# - settings.json を実行時に読むと、読めないときに全コマンドが止まるので表で持つ。
#   excludedCommands にあることはテストが照合する
# - 区切りは引用符の外だけを見る。引用符の中の `$(cat <<'EOF' ...)` は読まない
_SANDBOX_EXCLUDED_CMDS=" harness gh herdr "

_cw_end_word() {
  [ "$started" = 1 ] || return 0
  segnon=1
  if [ -z "$head" ]; then
    if [[ "$word" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
      assign=1
    else
      case "$word" in command | time | exec | nohup | builtin) ;; *) head=$word ;; esac
    fi
  fi
  word=""
  started=0
}

_cw_end_seg() {
  local h
  _cw_end_word
  if [ "$segnon" = 1 ]; then
    nseg=$((nseg + 1))
    _unquote "$head"
    h=$_OUT
    h=${h##*/}
    if [ -z "$hit" ] && [ -n "$h" ]; then
      case "$_SANDBOX_EXCLUDED_CMDS" in *" $h "*) hit=$h; hitassign=$assign ;; esac
    fi
  fi
  head="" assign=0 segnon=0
}

_cw_read_delim() {
  local j t="" ch
  j=$((i + 2))
  dash=0
  if [ "${s:j:1}" = '-' ]; then dash=1; j=$((j + 1)); fi
  while [ "${s:j:1}" = ' ' ] || [ "${s:j:1}" = $'\t' ]; do j=$((j + 1)); done
  while [ "$j" -lt "$n" ]; do
    ch=${s:j:1}
    case "$ch" in [[:space:]] | ';' | '|' | '&' | '(' | ')' | '<' | '>') break ;; esac
    t+=$ch
    j=$((j + 1))
  done
  delim=${t//[\'\"\\]/}
  i=$j
}

_cw_skip_body() {
  local line
  i=$((i + 1))
  while [ "$i" -lt "$n" ]; do
    line=${s:i}
    line=${line%%$'\n'*}
    i=$((i + ${#line} + 1))
    if [ "$dash" = 1 ]; then
      while [ "${line:0:1}" = $'\t' ]; do line=${line:1}; done
    fi
    [ "$line" = "$delim" ] && break
  done
  delim=""
}

_chained_excluded_cmd() {
  local s=$_ORIG_COMMAND n=${#_ORIG_COMMAND} i=0 c nx q="" word="" started=0 sub=0 dash=0 line
  local head="" assign=0 segnon=0 nseg=0 sep="" hit="" hitassign=0 delim="" heredoc=0
  while [ "$i" -lt "$n" ]; do
    c=${s:i:1}
    nx=${s:i+1:1}
    if [ -n "$q" ]; then
      word+=$c
      if [ "$q" = '"' ]; then
        if [ "$c" = '\' ]; then
          word+=$nx
          i=$((i + 2))
          continue
        elif [ "$c" = '$' ] && [ "$nx" = '(' ]; then
          sub=$((sub + 1))
          word+=$nx
          i=$((i + 2))
          continue
        elif [ "$sub" -gt 0 ]; then
          if [ "$c" = ')' ]; then
            sub=$((sub - 1))
          elif [ "$c" = '<' ] && [ "$nx" = '<' ] && [ "${s:i+2:1}" != '<' ]; then
            _cw_read_delim
            continue
          elif [ "$c" = $'\n' ] && [ -n "$delim" ]; then
            _cw_skip_body
            continue
          fi
        elif [ "$c" = '"' ]; then
          q=""
        fi
      elif [ "$c" = "$q" ]; then
        q=""
      fi
      i=$((i + 1))
      continue
    fi
    case "$c" in
      '\')
        if [ "$nx" = $'\n' ]; then
          i=$((i + 2))
          continue
        fi
        word+="$c$nx"
        started=1
        i=$((i + 2))
        continue
        ;;
      '#')
        if [ "$started" = 0 ]; then
          line=${s:i}
          line=${line%%$'\n'*}
          i=$((i + ${#line}))
          continue
        fi
        word+=$c
        ;;
      "'" | '"') q=$c; word+=$c; started=1 ;;
      ' ' | $'\t') _cw_end_word ;;
      $'\n')
        _cw_end_seg
        [ -n "$sep" ] || sep="改行"
        if [ -n "$delim" ]; then
          _cw_skip_body
          continue
        fi
        ;;
      ';' | '(' | ')' | '`') _cw_end_seg; [ -n "$sep" ] || sep=$c ;;
      '|')
        if [ "${s:i-1:1}" = '>' ]; then
          word+=$c
          started=1
        else
          _cw_end_seg
          if [ "$nx" = '|' ]; then [ -n "$sep" ] || sep='||'; i=$((i + 1)); else [ -n "$sep" ] || sep='|'; fi
        fi
        ;;
      '&')
        if [ "${s:i-1:1}" = '>' ] || [ "${s:i-1:1}" = '<' ] || [ "$nx" = '>' ]; then
          word+=$c
          started=1
        else
          _cw_end_seg
          if [ "$nx" = '&' ]; then [ -n "$sep" ] || sep='&&'; i=$((i + 1)); else [ -n "$sep" ] || sep='&'; fi
        fi
        ;;
      '<')
        if [ "$nx" = '<' ] && [ "${s:i+2:1}" = '<' ]; then
          word+='<<<'
          started=1
          i=$((i + 3))
          continue
        elif [ "$nx" = '<' ]; then
          _cw_read_delim
          heredoc=1
          _cw_end_word
          continue
        else
          word+=$c
          started=1
        fi
        ;;
      *) word+=$c; started=1 ;;
    esac
    i=$((i + 1))
  done
  _cw_end_seg
  [ -n "$hit" ] || return 0
  if [ "$nseg" -gt 1 ]; then
    printf '%s|%s' "$hit" "区切り $sep"
  elif [ "$hitassign" = 1 ]; then
    printf '%s|%s' "$hit" "先頭の変数の代入"
  elif [ "$heredoc" = 1 ]; then
    printf '%s|%s' "$hit" "heredoc"
  fi
}

# 走査は長さの 2 乗で遅くなり、hook の timeout (onFailure: block) で全 Bash が止まる。
# 長いコマンドは読まない (見逃しても除外が効かないだけで、deny は消えない)
_CHAIN_CMD_RE='(^|[^[:alnum:]_.-])(harness|gh|herdr)([^[:alnum:]_-]|$)'
if [ "$(printf '%s' "$_ORIG_COMMAND" | wc -c)" -le 8192 ] && [[ "$_ORIG_COMMAND" =~ $_CHAIN_CMD_RE ]]; then
  _chain=$(_chained_excluded_cmd)
  [ $? -ne "$_TOOL_FAILED" ] || exit 1
  if [ -n "$_chain" ]; then
    deny "sandbox の excludedCommands にある ${_chain%%|*} を、${_chain#*|} でほかのコマンドとつないでいます。つなぐと除外が効かず sandbox の中で動いて失敗します。${_chain%%|*} は単独の Bash で実行し、前後のコマンドは別の Bash に分けてください (cd は付けず、git -C や --repo などで場所を指定します)。"
  fi
fi

# 14. excludedCommands のコマンドを単独で実行するのに dangerouslyDisableSandbox を付けた Bash を deny
# - 除外したコマンドは付けなくても sandbox の外で動く
# - リダイレクトや二重引用符の中の $(...) があると除外の前方一致に外れ、sandbox の中で動いて失敗するので、
#   その形はフラグが要る。引数の無い形は、除外に当たるかをコマンドごとに確かめていないので通す
# - 引用の中の区切りはつなぎではない (`--body "a; b"`)。展開を含まない引用を Q に置き換えてから見る。
#   引用符が残る形は範囲を読み切れていないので、止めずに rule 15 に任せる
_UNFLAGGED_CMDS='harness|gh|herdr|docker|terraform|npm|npx|pnpm|yarn|git[[:space:]]+push|git[[:space:]]+pull'
_UNFLAGGED_RE="^[[:space:]]*($_UNFLAGGED_CMDS)[[:space:]]+[^][:space:];&|<>\$\`()'\"]*[^;&|<>\$\`()'\"]*\$"
if [ "$_UNSANDBOXED" = 1 ]; then
  _tr "$_ORIG_COMMAND" '\n' '\001'
  _dequoted=$(printf '%s' "$_OUT" | LC_ALL=C sed -E "s/'[^']*'|\"([^\"\\\\\`\$]|\\\\[^\`\$])*\"/Q/g") || { echo "sed failed" >&2; exit 1; }
  if [[ "$_dequoted" != *$'\001'* ]] && [[ "$_dequoted" =~ $_UNFLAGGED_RE ]]; then
    deny "${BASH_REMATCH[1]} は sandbox の excludedCommands にあり、dangerouslyDisableSandbox を付けなくても sandbox の外で動きます。dangerouslyDisableSandbox と、先頭の「$_UNSANDBOXED_PREFIX」(付けていれば) の両方を外し、${BASH_REMATCH[1]} のコマンドだけを単独で実行してください。"
  fi
fi

[ -n "$_ASK_REASON" ] && { _emit_ask; exit 0; }

# 15. dangerouslyDisableSandbox を付けた Bash は、前置きがあるときだけ通す
# - allow に一致するコマンドは、フラグを付けても確認も auto mode の判定もなしに sandbox の外で動く。
#   allow は project や --settings にもあり、hook からは全部を読めない。hook の出力にも、判定に回す指定が無い
# - つないだコマンドは全部が allow に一致しないと通らないので、どの allow にも無い 1 文を先頭に置かせれば判定に回る
# - 前置きに一致する allow が保存されていると判定に回らない。ダイアログの「今後は確認しない」で保存されうる
_prefix_allowed_in() {
  local cwd dir common f
  cwd=$(printf '%s' "$INPUT" | jq -r '.cwd // empty') || return 2
  set -- "$HOME/.claude/settings.json"
  for dir in "${CLAUDE_PROJECT_DIR:-}" "${cwd:-$PWD}"; do
    [ -n "$dir" ] || continue
    set -- "$@" "$dir/.claude/settings.json" "$dir/.claude/settings.local.json"
    # worktree のセッションは、元の checkout の settings.local.json も読み書きする
    common=$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || continue
    set -- "$@" "${common%/*}/.claude/settings.json" "${common%/*}/.claude/settings.local.json"
  done
  for f in "$@"; do
    [ -f "$f" ] || continue
    grep -qE '"Bash\(sh -c( :|:\*| \*)' "$f"
    case $? in 0) printf '%s' "$f"; return 0 ;; 1) ;; *) return 2 ;; esac
  done
  return 1
}
if [ "$_PREFIXED" = 1 ]; then
  _allowed_in=$(_prefix_allowed_in)
  case $? in
    0) deny "$_allowed_in の permissions.allow に、「sh -c : unsandboxed」に一致するルールがあります。残っていると、dangerouslyDisableSandbox を付けたコマンドが auto mode の判定なしで sandbox の外で動きます。ユーザーに、このルールを消すよう伝えてください。" ;;
    1) ;;
    *) echo "cannot check settings for the prefix rule" >&2; exit 1 ;;
  esac
fi
if [ "$_UNSANDBOXED" = 1 ] && [ "$_PREFIXED" = 0 ]; then
  deny "dangerouslyDisableSandbox を付けたコマンドは、そのままだと settings の allow に一致したときに判定なしで sandbox の外で動きます。sandbox の中で動くなら、フラグを外してください。外で動かす必要があるなら、フラグを付けたまま、先頭に「$_UNSANDBOXED_PREFIX 」を足して同じコマンドを実行し直してください (auto mode の判定に回ります)。"
fi
exit 0
