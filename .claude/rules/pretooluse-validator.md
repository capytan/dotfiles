---
paths:
  - "configs/claude/hooks/**"
  - "configs/claude/settings.json"
  - ".github/workflows/hooks-test.yml"
---

# PreToolUse validator

## 検査の範囲

破壊的な操作（force push、`git reset --hard`、`git clean`、`git rm -f`、`git update-ref -d`、`git worktree remove --force`、`rm`、`find -delete`、`rimraf`）は settings.json の ask が確認に回し、validator は検査しない。ask はコマンドの先頭の語から照合するので、検索語や heredoc に書いただけの語では確認が出ない。

ask は列挙した書き方だけに一致する。`git push -qf` のような短いオプションの組み合わせ、`/usr/bin/git reset --hard`、`bash -c "git reset --hard"`、`mise exec -- git reset --hard`、`git submodule foreach git reset --hard` などほかのコマンドを経由する形は一致せず、auto mode の分類器だけが判定する。分類器は、依頼の中で指示された操作を通すことがある。

検査は事故を防ぐためのもので、コマンド文字列に危険な pattern が現れるかだけを見る。引用符・バックスラッシュ・行継続で割った語 (`cat .e""nv`)、変数、glob、`eval` で書いた形は検査しない。その形は、allow のルールに一致しなければ auto mode の分類器が判定する。鍵、`.env`、`~/.ssh`、`~/.aws` などの読み取りは sandbox の denyRead も止める。rules 8/9 を残すのは、`~/.kube` や `.netrc` など sandbox から読めるパスがあり、`cat` は allow に一致して分類器を通らないため。検出する書き方を足すと誤検出も増えるので、足す前にほかの仕組みで止まらないかを確かめる。

## 実行されないテキスト領域の除去

pattern の検査だけだと、実行されないテキストに書かれた literal まで拾う。PR 本文を heredoc で組み立てて `k.pem` に触れただけ、`git commit -m "add id_rsa handling"` と書いただけで deny される。実害ゼロの deny はゲートへの信頼を下げ、エージェントに迂回経路を探させる動機になるので、判定前にテキスト領域を落とす。

**最重要の不変条件**: 除去してよいのは bash の意味論から「実行されない」と**証明できる**形だけ。判定に迷う入力は必ず「除去しない = 従来どおり検査する」側 (fail-closed) に倒す。逆に倒すと silent allow になり、ゲートが黙って開く。

### `_is_inert_text`

bash が double quote 内 / unquoted heredoc 本文で**実行**を起こせるのは `` `...` `` / `$(...)` / `${ ...; }` (bash 5.3 の funsub) の 3 形式だけ。`$var` は展開されるだけで、展開結果がコマンドとして再パースされることはない（`MSG='; cat k.pem'` でも `git commit -m "$MSG"` は何も読まない）。よってこの 3 つを含まないテキストは実行されない。**構文の近似ではなく文字列包含の判定**なので bash 側とズレようがない。フラグ値・heredoc 本文・`_skip_path_rules` の 3 箇所でこの 1 関数を共有する。

### フラグ値 (`_strip_flag_values`)

先に引用符付きの値を見つけ、その手前のテキスト（`\n` `|` `;` `&` `` ` `` の最後の区切り以降）から segment の先頭語を求める。**先頭語が `git` / `gh` のときだけ**空にする。値の中に区切り文字が入りうる（`--body "a && b"`）ので、segment 分割を先にやると壊れる。single quote は bash が展開しないので無条件、double quote は `_is_inert_text` が真のときだけ。

フラグ名だけでは値が不活性か決まらない。`ssh h -t "cmd"` の `-t` は pty フラグで値はリモートで実行され、`curl -b "..."` の `-b` は cookie。

### heredoc 本文 (`_strip_heredoc_bodies`)

- **消費者は allowlist** (`cat` / `tee` / `git` / `gh`)。blocklist でインタプリタを列挙する方式は列挙漏れがそのまま silent allow になる（`ssh host <<EOF` は本文をリモートシェルが実行するが、`sh` の前が英数字 `s` なので `(sh|bash|…)` に永久に一致しない）。allowlist なら未知のコマンドは自動的に検査側へ落ちる
- 判定対象は heredoc が属するコマンド（`;` `&` で区切った chunk）の**先頭語だけ**。行全体を見ると `cat > shell/zsh/x.zsh <<'EOF'` のリダイレクト先パスをインタプリタと誤認する
- pipeline は**全 segment**が allowlist に入ること。行末が `|` / `\` なら残りが次行にあり全体が見えていないので除去しない（`cat <<'EOF' |` + 次行 `bash`）
- delimiter に `'` `"` `\` があれば quoted = 本文はリテラルなので無条件に捨てる。`<<\EOF` も bash では quoted で終端は `EOF`（`\` を剥がさないと終端が永久に一致しない）。unquoted は `_is_inert_text` が真のときだけ捨てる
- **fail-safe**: delimiter が見つからないまま読み切ったら、除去結果を捨てて**入力そのもの**を返す。戻り値は「完全に除去済み」か「入力そのまま」の 2 状態だけ。`cat "a << b"` のような誤認で以降の行を丸ごと落とすと、そこに隠れた実コマンドが allow される
- state は `delim` 1 本。`skip` との二重持ちは desync を招き、post-loop の抜けを見えなくする

### `_skip_path_rules` (rules 8/9 の事前 bypass)

`echo` / `printf` / `git commit|log|…` で始まるコマンドは rules 8/9 を飛ばすが、これも「実行されないテキスト」が前提なので `_is_inert_text` を AND する。無条件だと `echo "$(cat <秘密鍵>)"` が素通りする。

`_skip_path_rules` は許可リストで、1 segment（`2>&1` は除く、`<` `>` を含まない）の `echo` / `printf` / `history` と、text-only の git subcommand だけに効く。subcommand の後ろは、`-F` / `-O` を含む短い option の束（blame の `-S`、commit の `-t` も）、`--file` / `--contents` / `--template` / `--ignore-revs-file` / `--pathspec-from-file` / `--output` / `--orderfile` の省略形（git は一意な先頭一致を受け付ける）、絶対パス・`~` の語、引用符・`$` を含む語を含まないときだけ飛ばす。`.pub` などの suffix の除外は、すべてのコマンドで語ごとに行う。

`git diff` は `_skip_path_rules` に含めない。2 つのパスの片方が作業ツリーの外なら、`--no-index` が無くても作業ツリーの外のファイルを読むため。

## 機密パス方針 (rules 8/9 と settings.json)

対象パスの正は `test-pretooluse-validate-command.sh` の `SENSITIVE_PATHS` 表 (1 行 = `tier|kind|name|表示トークン`)。テストが 3 つを照合する: settings.json の deny/ask にある `Read(`/`Edit(` エントリとの完全一致、kind ごとの代表コマンドに対する rules 8/9 の判定、deny/ask メッセージへの表示トークンの包含。パスを足すときは表に 1 行足してテストを落とし、落ちた箇所を直す。機密でないパスの `Edit()` だけを deny するとき (承認なしで動く script の書き換えを止めるなど) は、同じテストの `EDIT_ONLY_DENY` に足す。validator の対象にならないので、実行と読み取りは止まらない。

生成ではなく照合にしたのは、validator の runtime 依存を増やさないため。表を runtime に読ませると、読めなかったときに全コマンドが止まるか (fail-closed)、鍵の deny が黙って消える。settings.json は `~/.claude/` への symlink 先そのもので、生成物にすると生成忘れがそのまま食い違いになる。

意図的な非対称は kind の定義に置き、テストで振る舞いを固定している:

- `key`: validator は `.pub` を除外、settings.json は `N*` なので `.pub` も deny。file tool が厳しい側に倒れているだけ。negation (`Read(!...)`) は `~/.ssh/...` のような anchored ルールから除外できないので揃えきれない
- `dotenv`: validator はテンプレート (`.example` 等) を除外、settings.json は `//**/.env*` で ask。validator は名前の途中の `.env` (`prod.env`、glob の `*.env`) も拾わない。settings.json の `.env*` も `prod.env` には当たらないので、ここは揃っている
- `dotenv` / `home-dir` の直前の文字: validator は直前が英数字・`_`・`*` のときは拾わない (`public.ecr.aws/` のようなドメイン名)。`\` は除外しない (クォートの外の `cat \.env` は `.env` を読むので、`grep '\.env'` の誤検知は残す)
- `ext` / `key`: validator も settings.json (`//**/`) も cwd の内外を問わない。例外は pem で、settings.json は cwd と `~/ghq` と `~/dev` だけ。`Read()` の deny は sandbox にも反映されるので、`//**/` にすると `/etc/ssl` の証明書が読めなくなる
- `home-dir` / `home-file`: validator は場所を問わず拾い、settings.json は `~/` 配下だけ。Bash の文字列からは `~` / `$HOME` / 絶対パスを区別できないので、validator は場所を問わないしかない
- `file-only` (`*key*` 等): settings.json だけ。Bash では false positive が多すぎるので validator は拾わない。`*token*` と `*key*` は `!` で除外するために相対パターンにしてあり、cwd の外には反映されない。`*password*` と `*secret*` は cwd と `~/ghq` と `~/dev` だけ (`//**/` はディレクトリ名にもマッチし、その下が全部 ask になる)
- `root-only` (`*.key`): settings.json の `//**/` の ask だけ。validator は拾わない
- `read-only` / `edit-only` (`.dev.vars*`): 読み取りは ask、編集は deny。どちらも settings.json の `//**/` だけで、validator は拾わない。編集を deny にするのは、sandbox の書き込みの拒否に反映させるため (ask は反映されない)
- Linux の sandbox の `denyRead` は `//**/` のパターンを対象にしないので、鍵と pfx / p12 / jks の `Read()` deny には相対パターンも置く
- `source` (`!**/*.rb` 等): settings.json だけ。名前に key や token を含むソースコードを ask から除く。`!` は前にあるルールだけを打ち消すので、`*token*` と `*key*` の後ろ、`*password*`、`*secret*`、`.env`、`secrets/` の前に置く (並びもテストで固定)。password と secret を除かないのは、`secret_token.rb` や `secrets.tf` のように値を直に書くファイルがあるため。設定やメモに使う拡張子 (`.json` `.yml` `.txt` `.md` など) と拡張子なしは除かない。除く側を列挙するのは、知らない拡張子を ask に残すため

settings.json には意味の重複する行 (deny 側の `Edit()` など) が残っており、表は現状をそのまま記述している。整理するときは kind の定義ごと変える。

## jq の失敗は exit 1

`tool_input.command` を取る jq、`deny()` / `ask()` の出力を作る jq が失敗したときは、出力なしの exit 0（= allow）にせず診断を stderr に出して exit 1 にする。`command` が無い・null・空文字は空コマンドとして allow。文字列以外と、`tool_input` が object でない入力は exit 1。

## 残る既知の false positive

`git` / `gh` 以外のコマンドのフラグ値や検索語に危険な literal を書くと、deny か ask になる（`rg 'k\.pem' src` 等）。除外の指定（`git diff -- ':!.env*'`、`grep --exclude='.env*'`）も、パスの literal を含むので ask になる。これは意図的なトレードオフ。回避は heredoc (`cat <<'EOF'`) かファイル経由。

## 変更するときは

`configs/claude/hooks/test-pretooluse-validate-command.sh` の `rule 0: bypass 回帰` section は、確認済みの bypass を固定したもの。削らないこと。テストコマンド（bash 5 / `/bin/bash` 3.2）と CI の実行条件は root `CLAUDE.md` の Commands を参照。

## excludedCommands のつなぎ (rule 13)

`harness` / `gh` / `herdr` を `;` `&&` `||` `|` 改行・先頭の変数の代入・heredoc・`$(...)` でほかとつなぐと、sandbox.excludedCommands の前方一致に外れて sandbox の中で動き、失敗する。deny にすると、sandbox の外での再実行に進まず単独実行へやり直させられる。引用符の外だけを読む（`--text "a; b"`、`--jq '.[] | .x'` は単独）。heredoc の本文は読み飛ばす。対象は表 `_SANDBOX_EXCLUDED_CMDS` で持ち、settings.json の excludedCommands にあることをテストが照合する（実行時に読むと、読めないとき全コマンドが止まる）。

## excludedCommands の dangerouslyDisableSandbox (rule 14)

除外したコマンドを単独で実行するのに `dangerouslyDisableSandbox: true` は要らない。付けなくても sandbox の外で動くので deny して付けずにやり直させる。対象は、先頭が `_UNFLAGGED_CMDS` のコマンドで引数があり（引数の無い形は、除外に当たるかをコマンドごとに確かめていないので通す）、引用の外に `;` `&` `|` `<` `>` `(` `)` と改行が無く、展開 (`$`、バッククォート) を含まないものだけ。rule 13 はリダイレクトと引用符の中の `$(...)` をつなぎに数えないが、その形は除外の前方一致に外れて sandbox の中で動き失敗するので、フラグが要る。迷う形はここでは止めず、rule 15 に任せる。

## dangerouslyDisableSandbox の前置き (rule 15)

フラグ付きの実行は、先頭に `sh -c : unsandboxed;` があるときだけ通し、無ければ deny してやり直させる。allow に一致するコマンドは、フラグを付けても確認も auto mode の判定もなしに sandbox の外で動く。sandbox が隠す認証情報を親ディレクトリや glob から読むこと、`git commit` の hook やテストの runner を sandbox の中で書き換えてから外で動かすことが、これで通ってしまう。

- コマンドを列挙して ask にしないのは、allow が project、`settings.local.json`、`--settings` にもあり、hook から全部を読めないため。列挙に無いものが判定なしで外に出る
- 全部を ask にしないのは、allow に無いコマンドまでダイアログになるため。hook の出力には、auto mode の判定に回す指定が無い
- `;` でつないだコマンドは、全部が allow に一致しないと通らない（[Permissions](https://code.claude.com/docs/en/permissions)）。`sh -c : unsandboxed` は何もしない 1 文で、読み取りだけのコマンドの一覧に無く、`Bash(*)` や `Bash(sh *)` のような広い allow は auto mode で無効になる。ask と deny は、つないだコマンドの 1 つずつに当たるので変わらない
- 変数の代入 (`X=1 cmd`) を前置きにしないのは、`for` や `#` で始まるコマンドに付けられないため
- 前置きは最初に外してから検査する。残すと rule 13 が `gh` などのつなぎに数える
- ダイアログで「今後は確認しない」を選ぶと、つないだコマンドごとに allow が保存される。`Bash(sh -c : unsandboxed)` が入ると判定に回らなくなるので、前置き付きのときは user と project の settings（worktree なら元の checkout の分も）を見て、あれば消すよう案内して deny する。`--settings` で渡したファイルは場所が分からないので見ない
