---
name: update-local-tools
description: uv・mise・Homebrew のローカルツールと gh の拡張（gh extension）と zeno.zsh を、サプライチェーン侵害の事前確認（公開から 7 日の見送り、advisory と報道、署名、差分コード）を挟んでから更新する。候補を表にして承認を得てから実行する。「ツール更新して」「ローカルツールを更新」「brew/mise/uv を更新」「brew upgrade して」「mise を最新に」「uv self update して」「uv tool を直して」「gh extension を更新」「gh の拡張を更新」「zeno を更新」等で発動する。プロジェクトの依存（package.json、pyproject.toml、Gemfile など）の更新には使わない。
allowed-tools: Bash, Read, WebSearch, WebFetch, AskUserQuestion
---

# Update Local Tools — 侵害確認つきでローカルツールを更新する

## 守ること

- 公開から 168 時間未満の版は、brew の formula・cask と修正版の例外を除き見送る（以下「7 日ルール」。brew の扱いは版の上げ方のルールの表）
- 記録は会話に表を出すだけで、ファイルには残さない
- 特定ツール 1 つだけの更新を頼まれた場合も手順は同じ。対象をそのツールに絞って回す
- 手順 1〜3 は読み取りだけ。承認の前に更新系コマンド（`uv self update`、`uv tool install/upgrade`、`mise self-update`、`mise use`、`mise upgrade`、`brew upgrade`、`gh extension install/upgrade`、拡張のディレクトリの `mv`、zeno.zsh の `git checkout`）を実行しない
- 承認の範囲を広げない。承認後に版が変わった（`brew update` をやり直した等）ら表を作り直す
- 落とした成果物は検証だけに使い、実行しない
- `~/dotfiles` の本体のブランチを切り替えず（main のまま）、本体で commit しない。mise config、`install.sh`、固定したバージョン（`pins.md`）の変更は、origin/main から切った worktree のブランチに commit し、PR にする。merge はしない

## 前提（この環境の事実）

| 項目 | 事実 | 手順への影響 |
|---|---|---|
| sandbox | sandbox はネットワークと `~/.config/gh` を止めるので、収集と確認のコマンドは sandbox の外で動かす必要がある。そこで settings の excludedCommands と allow に `bash ~/.claude/skills/update-local-tools/scripts/collect.sh` と `check.sh`（引数つきも）を入れ、auto mode の判定なしで外で動くようにしてある。`brew-collect.sh` も外で動くが、`brew update` が Homebrew の状態を変えるので allow に入れず、auto mode の判定に回す。sandbox の中と外で `$TMPDIR` が違う（中は `/tmp/claude-*`、外は `/var/folders/...`） | 手順 1・2 は script 3 本を、書いたとおりの文字列で 1 本ずつ単独で呼ぶ。`"${SKILL_DIR}"` などの変数、`cd`、`;`・`&&`・`|`、前に付けた変数の代入があると allow に当たらず auto mode の判定に回る。excludedCommands にも当たらず sandbox の中で走ると、script は「gh の認証が読めないので止める」と出して止まるので、付けたものを外して呼び直す。script は settings の deny で Edit・Write できないようにしてある（承認なしで外で走るため）。直すときは dotfiles の worktree で直して PR にする。script の出力（`$OUT` = 外の `$TMPDIR/local-tools/`）は script が表示するパスを Read で読む |
| uv | `uv` は safe-chain のシェル関数（`wrapSafeChainCommand`）で包まれている。本体は `~/.local/bin/uv` | 更新系（`uv tool install` など）は `uv` で呼び、safe-chain を通す。`command -v safe-chain` が空なら更新系を止めて報告する。読み取りは `command uv` でよい |
| mise のインストール経路 | 今は `~/.local/bin/mise`（standalone）。brew 経由だと `mise self-update` は使えない | 手順 1 で経路を判定して分岐する |
| mise の検証設定 | aqua の cosign/slsa/github_attestations/minisign、github の attestations/slsa、`node.verify` が有効 | 署名の定義があるツールは mise がインストール時に検証する。checksum の定義しか無いツールもあるので、`check.sh` が `mise tool <name> --json` の `security` で分ける |
| mise config | `~/.config/mise/config.toml` は `~/dotfiles/configs/mise/config.toml` への symlink。全ツールを完全な版で固定している | `mise outdated` は `--bump` を付けないと何も出ない |
| global の config の差し替え | `MISE_GLOBAL_CONFIG_FILE` は global の config を 1 つのファイルに置き換え、`mise use -g` はそのファイルに書く。ただし `$HOME` の下を cwd にすると、`~/.config/mise/config.toml` は project の config として読まれ、global より強い（mise の doc「Configuration」） | `mise use -g` は cwd を `/` にし、`MISE_GLOBAL_CONFIG_FILE` を worktree の config に向けて呼び、その変更を PR にする。ツールはその場で入るが、本体の config は古い版のままなので、新しい版が効くのは merge のあとに本体を pull してから |
| uv tool の Python | mise の Python（例 `~/.local/share/mise/installs/python/3.13.3`）で入れた uv tool は、その Python が消えると "environment not found" で壊れる | uv tool は `--managed-python --python <PYVER>`（手順 1 で決める minor）を付けて uv が管理する安定版の Python で入れ、mise の Python から切り離す。参照先は `$(uv tool dir)/X/pyvenv.cfg` の `home` で分かる |
| gh の拡張 | `~/.local/share/gh/extensions/gh-<name>/` に入る。precompiled（Release の asset）と script（repo の clone）がある。gh 本体は brew の formula | 種類ごとに `gh-extension.md` の手順で候補を決め、手順 4 で今のディレクトリを外に移してから `install --pin` で固定して入れる |
| zeno.zsh | `~/.local/share/zeno` の git clone。上流に tag も release も無いので、`~/dotfiles/install.sh` の `ZENO_COMMIT`（40 桁の sha）で固定している。`install.sh` は clone と、その commit への checkout しかしない | 更新は checkout と、worktree の `install.sh` の `ZENO_COMMIT` の書き換えで行い、PR にする。merge までに本体の `install.sh` を実行すると、古い commit に戻る |

## 版の上げ方のルール

| 対象 | ルール |
|---|---|
| 見送り日数 | 公開時刻から今までの経過を時間単位で計算し、brew の formula・cask を除き、168 時間（7 日）未満の版は候補にしない。168 時間以上の版のうち最新を候補にする。日付の差で数えない（10-13 15:38Z 公開の版は 10-20 02:50Z の時点で 155 時間なので見送り） |
| 修正版の例外 | brew 以外で、現行版に advisory があり、修正版が 168 時間未満なら、候補に残して表で目立たせ（印 `要判断`）、承認時に個別に決める |
| homebrew/core の formula | 168 時間未満だけを理由に見送らない。巻き込み依存も同じ。brew は最新版しか入れられないので、見送ると更新の多い formula と依存が上がらないままになる。homebrew/core は review を通ってから bottle が作られ、attestation で検証される。代わりに advisory、報道、署名・attestation、差分の確認を必ず通し、表に経過時間を残す。homebrew/core かは `brew info --json=v2 <name>` の `.tap` で見る |
| mise | メジャー内に留める。python・ruby は minor もメジャー扱いで patch のみ。0.x 系は先頭番号（`0`）だけをメジャーと見なし、minor も上げる |
| mise の例外: gcloud | 版ごとにメジャー番号が上がる（`588.0.0` → `589.0.0`）ので、メジャー内のルールを外して最新まで上げる。7 日ルールと侵害確認はほかと同じにかける |
| brew・uv tool・gh の拡張 | メジャー跨ぎは表で印（`メジャー跨ぎ`）を付け、既定は除外。承認時に選べるようにする。0.x の扱いは mise と同じ |
| 候補の条件 | 候補は現在の版より新しいこと。7 日ルールで選んだ版が現在以下なら「候補なし」 |
| cask・第三者 tap の formula | brew は最新版しか入れられない。168 時間未満でも見送らず、手順 2 を全部通して要判断にし、結果を表に出して 1 件ずつ承認を取る |
| 固定したバージョン | mise と同じくメジャー内で、7 日ルールをかける |
| zeno.zsh | 公開時刻は GitHub の repository activity API（`GET /repos/{o}/{r}/activity`）の `timestamp`。main に push・PR の merge が届いた、GitHub 側の時刻で、作者が書き換えられる commit の日時は使わない。候補は 168 時間前の時点の main の先頭（その時刻以前で最新の activity の `after`）。168 時間前以前の activity が取れなければ公開時刻不明として見送る（update-nvim-plugins の「版の上げ方のルール」と同じ） |

## Execution Process

手順 1 と 2 の機械的に取れる部分は script 3 本（`collect.sh`、`brew-collect.sh`、`check.sh`）にまとめてある。呼び方は前提の表の sandbox の行に従う。ツールの種類ごとの事実と、印の意味、script が失敗したときに手で回すコマンドは `${CLAUDE_SKILL_DIR}/references/` の `uv.md`・`mise.md`・`brew.md`・`gh-extension.md`・`zeno.md`・`pins.md` にある。script の出力に印や失敗が出た種類のファイルだけを Read する。references に書いた小さな script（`gh-releases.sh`、`tip-status.sh` など）は `bash "${SKILL_DIR:?}/scripts/<名前>.sh"` で呼ぶ。`SKILL_DIR` は `${CLAUDE_SKILL_DIR}`（references の中では展開されないので、ここに書かれた値を使う）で、使うブロックの先頭で定義し直す。

dotfiles への `git` は 2 か所に向く。本体（`~/dotfiles`。`~/.config/mise/config.toml` は symlink でここの config を指す）は `git -C ~/dotfiles`、手順 4 で作る worktree は `git -C "$WT"` と書いている。本体では fetch・status・pull・`worktree add` など読み取りと main の更新だけを行い、ブランチの切り替えと commit は worktree で行う。始める前に次で cwd を確かめ、`DOTFILES` なら `git -C ~/dotfiles` の `-C ~/dotfiles` を外す（cwd と同じ repo に `-C` を付けない、グローバルの CLAUDE.md の決まり）。シェルの変数は Bash の呼び出しをまたいで残らない。`br`・`WT` は手順 4 で `$TMPDIR/local-tools-state.sh` に書き、使うブロックの先頭で `. "$TMPDIR/local-tools-state.sh"; : "${WT:?}"` と読み込む（`br` は時刻から作るので計算し直すと別の名前になり、`WT` が空だと `git -C ""` が cwd の repo に向く）。

Bash ツールは zsh で動くので、次を守る（`scripts/` は `bash` で呼ぶので対象外）。
- `path`・`fpath`・`cdpath`・`manpath`・`status`・`argv`・`commands` を変数名に使わない。`path` などは同名の大文字の変数と連動する配列で、代入すると `PATH` などが壊れる（`gh`・`jq` が `command not found` になる）。`status` は読み取り専用、`commands` は特殊な連想配列で代入が失敗し、`argv` は `$@` を書き換える。ほかにも `options` など zsh が定義する名前があるので、`names`・`tool_dir` のような名前にする
- 引用符なしの `$VAR` は空白でも改行でも単語に分かれない。`names="a b"` を `for x in $names` や `brew upgrade --formula $names` に渡すと 1 つの値として渡る。空白を含まないツール名なら `${=names}` で分けるか `xargs` に渡す。空白を含みうるパス（`/Applications/Visual Studio Code.app` など）は `${=names}` だと途中で切れるので、配列（`paths=(...)` と `"${paths[@]}"`）にする

始める前に本体を origin/main にそろえる。

```bash
[ "$(pwd -P)" = "$(cd ~/dotfiles && pwd -P)" ] && echo DOTFILES || echo OTHER
if [ "$(git -C ~/dotfiles branch --show-current)" = main ]; then git -C ~/dotfiles pull --ff-only; else echo NOT-MAIN; fi
git -C ~/dotfiles status --short
```

- `NOT-MAIN` が出たとき、`pull --ff-only` が止まったときは、エラー処理の表に従って止める
- `status` に `configs/mise/config.toml` か `install.sh` が出たら止めて報告する。手順 1 は本体の config を読み、手順 4 は origin/main から切った worktree に書くので、両者が違うと候補と PR がずれ、merge のあとの pull もぶつかる

### 手順 1: 候補の収集（読み取りのみ）

brew を対象に入れるときは、先に brew の収集を 1 回だけ流す。続けて全種類の収集を流す。

`collect.sh` と `check.sh` は、Bash ツールの既定の timeout（120 秒）を超える（2026-12-21 は `collect.sh` が 120 秒超、全候補の `check.sh` が 2 分 15 秒）。超えると background に回り、終わるまで出力を読めない。どちらも Bash ツールの `timeout` を 600000 にして呼ぶ。

```bash
bash ~/.claude/skills/update-local-tools/scripts/brew-collect.sh
```

```bash
bash ~/.claude/skills/update-local-tools/scripts/collect.sh
```

- `collect.sh` は基準時刻を決め、候補を `kind name cur cand published hours repo marks` の TSV にして表示する。経過時間は基準時刻からの時間（小数 1 桁）で、168 時間の判定は秒で比べてある。表の基準時刻と経過時間はこの出力を使う
- 版の上げ方のルール（メジャー内、python・ruby は minor 内、0.x、gcloud、7 日ルール）で選んだ版が cand に入る。cand が `-` の行は候補なし
- 印（marks）: `メジャー跨ぎ`、`メジャー跨ぎの X は対象外`（固定したバージョンと mise）、`壊れている`、`mise の Python`、`現行版に既知の脆弱性（OSV）`、`依存が 168 時間未満: …`（第三者 tap の依存。親も要判断）、`revision だけ`、`第三者 tap`、`sha256 :no_check`、`== 固定`、`Rosetta`、`種類が変わる`、`基準が 168 時間未満`、`別の系統`（force push の疑い）、`公開時刻不明`、`公開時刻不明の依存: …`（親も見送り）、`168 時間未満`（homebrew/core の formula。見送りの理由にしない）、`core の依存が 168 時間未満: …`（同じく理由にしない）、`新しく入る`（今は入っていない依存）、`依存のメジャー跨ぎ`（自分で入れていない依存。表に出すだけで、その依存の判定も親の判定も変えない）、`一緒に上がる: …`（親を上げると一緒に入る依存と dependents）。意味と扱いは references と下の判定の表に従う
- 「失敗」の節に出た種類は、references の「手順 1」のコマンドを手で回して補う
- uv 管理の Python の minor（以下 `<PYVER>`）は出力の先頭に出る（入っている uv 管理の安定版のうち最新の minor）。安定版が 1 つも無いとき、find が pre-release を返したとき、より新しい minor の安定版が出ているときは、使う minor を表に `Python の minor` の行として出し、承認を取ってから変える

script が見ているものは次のとおり（詳しくは references の「手順 1」）。

| 種類 | reference | 見るもの |
|---|---|---|
| uv 本体 | `uv.md` | GitHub Release（`uv self update` に `--exclude-newer` が無いため） |
| uv tool、uv 管理の Python | `uv.md` | `uv tool list --show-version-specifiers`、壊れた tool、印 `mise の Python`、PyPI の公開日、python-build-standalone のビルド |
| mise 本体、mise のツール | `mise.md` | インストールの経路（standalone か brew か）、`mise outdated --bump`、メジャー内の候補 |
| Homebrew | `brew.md` | `brew update` のあと `HOMEBREW_NO_AUTO_UPDATE=1` で outdated、自分で入れた formula、`--vulnerable`、巻き込まれる依存 |
| gh の拡張 | `gh-extension.md` | `gh extension list`、種類（precompiled・script）、Release の `published_at` か activity API の 168 時間前の default branch の先頭 |
| zeno.zsh | `zeno.md` | `ZENO_COMMIT` と、activity API の 168 時間前の main の先頭 |
| 固定したバージョン | `pins.md` | origin/main の `gitleaks.yml`、workflow の `uses:`、`NVIM_VERSION`、README の safe-chain と、GitHub Release |

### 手順 2: 侵害の事前確認（候補ごと）

2-1 と 2-2 は全候補で行う。2-1 で 168 時間未満と分かった候補（brew の候補を除く）は、2-2 で現行版に advisory がなければ見送りが決まるので、2-3・2-4 を省く。現行版に advisory があれば修正版の例外として 2-3・2-4 も行う。

2-1 は `collect.sh` の出力で済んでいる。2-2 の advisory、2-3、2-4 は次の 1 回でまとめて取る。

```bash
bash ~/.claude/skills/update-local-tools/scripts/check.sh
```

- 候補ごとに advisory（repo と ecosystem）、署名・checksum（uv・mise 本体と precompiled の gh の拡張は asset を落として attestation と digest を照合、uv tool は PyPI の provenance）、compare の危険箇所（危険なファイル、SHA で固定していない `uses:`、workflow の危険な行）を `$OUT/check.md`（2 回目からは `check-2.md`、`check-3.md`。前の結果は残る）に書く。表示は候補ごとの 1 行の要約（advisory の件数、署名、SHA で固定していない `uses:` の件数、失敗）だけなので、判定に使う節は最後に表示される「全文」のファイルを Read で読む。compare の全文は `$OUT/compare/<名前>.txt`（2 回目からは `compare-2/`、`compare-3/`）に残る
- 要約の行の末尾に `advisory=… 差分=…` が出る。値は `確認済み`（advisory は `確認済み（OSV）` と `確認済み（OSV、候補版は未確認）` もある。後者は入っているバージョンだけを OSV で調べた結果）、`確認不可`（引き先が無い）、`取得失敗`（rate limit などで引けなかった）、`未実施`（`差分=未実施` の候補を見送りから外すときは `check.sh --full <名前>` で取る）。この行が無い候補は `確認の記録なし` と出る
- brew 以外で、168 時間未満かつ脆弱性の印が無い候補は advisory だけを出す。advisory を読んで現行版が影響を受けると分かった候補は、`bash ~/.claude/skills/update-local-tools/scripts/check.sh --full <名前> ...` で 2-3・2-4 も取る
- cask と第三者 tap の formula は、tap のファイルの差分（url のホスト、sha256、install の変更）を読む。action は全ファイルの変更を読む
- script は判定しない。現行版・候補版が `vulnerable_version_range` に入るか、差分に説明のつかない変更が無いかは、出力と compare の全文を読んで決める。tag が見つからない・repo が分からない候補は、手で探して `compare-risky.sh` を呼ぶか「コード確認不可」と書く
- 報道の確認（2-2 の WebSearch）は自分で行う。WebSearch は承認が出ないので、サブエージェントに分けない（エージェントごとに sandbox の外のコマンドの判定が要るため）

#### 2-1. 公開日

手順 1 の出力に経過時間がある。手で取り直すときは、公開時刻を `bash "${SKILL_DIR:?}/scripts/hours-since.sh" <公開時刻>` に渡す。

| 対象 | 取り方 |
|---|---|
| uv・mise 本体 | 手順 1 の GitHub Release の `published_at` |
| uv 管理の Python のビルド | python-build-standalone のリリース（手順 1 で分かった tag）の `published_at`。CPython の版の公開日ではなく、uv が取りに行くビルドの公開日で数える |
| uv tool | PyPI の `upload_time_iso_8601` |
| mise ツール | `mise ls-remote <tool>@<prefix> -J` の `created_at` |
| gh の拡張（precompiled） | GitHub Release の `published_at`。goreleaser の draft から公開する repo もあるので `created_at` は使わない |
| brew formula・cask | tap の commit 日。パスは `brew info --json=v2 <name>` の `.ruby_source_path`、repo は `.tap`（`homebrew/core` → `Homebrew/homebrew-core`、`<o>/<r>` → `<o>/homebrew-<r>`） |
| zeno.zsh、gh の拡張（script） | 手順 1 の activity の `timestamp`。commit の日時は使わない |

brew の tap の commit 日の取り方は `brew.md` にある。

#### 2-2. advisory と報道

```bash
gh api 'repos/<o>/<r>/security-advisories?per_page=10' --jq '.[] | "\(.ghsa_id) \(.severity) \(.published_at) \(.vulnerabilities|map("\(.vulnerable_version_range) patched=\(.patched_versions)")|join(";"))"'
gh api 'advisories?ecosystem=pip&affects=<name>&per_page=10' --jq '.[] | "\(.ghsa_id) \(.severity) \(.summary)"'
gh api 'advisories?ecosystem=pip&affects=<name>&type=malware&per_page=10' --jq '.[] | "\(.ghsa_id) \(.severity) \(.summary)"'
```

- 現在の版・候補の版がそれぞれ `vulnerable_version_range` に入るかを見る。現行版が影響を受けるなら修正版の例外ルールを適用する（homebrew/core の formula は経過時間で見送らないので要らない）
- ecosystem は uv tool が `pip`、mise の npm backend が `npm`、Go で書かれた gh の拡張が `go`
- `/advisories` は `type=malware` を付けないと悪意のあるパッケージを返さないので、両方を引く。候補版が該当すれば見送り
- WebSearch で `<tool> <version> compromised OR malicious OR "supply chain"` を調べる。出典が 1 つしかない主張や、版の合わない記事は「未確認」として表の注記に書く。WebSearch が使えず調べられなければ要判断

#### 2-3. 署名・checksum

| 対象 | 検証 |
|---|---|
| uv 本体 | 一時ディレクトリに成果物を落として `gh attestation verify <file> --repo astral-sh/uv`。成功すれば signer は `astral-sh/uv/.github/workflows/release.yml` |
| mise 本体 | `mise self-update` が置き換え前に署名を検証する。追加で確かめるなら uv と同じく `gh attestation verify <file> --repo jdx/mise` |
| mise ツール | `check.sh` の出力を表に写す。署名の定義（attestation・slsa・cosign・minisign・gpg）があれば「mise が検証」、checksum だけなら「署名なし（checksum のみ）」 |
| uv 管理の Python のビルド | リリースの asset の digest で GitHub attestation を引く（`uv.md` のコマンド）。1 件以上あれば「attestation あり」 |
| uv tool | PyPI の provenance を `curl -s -H 'Accept: application/vnd.pypi.integrity.v1+json' https://pypi.org/integrity/<name>/<version>/<file>/provenance` で取る。404 なら「provenance なし（PyPI の hash のみ）」 |
| brew formula | homebrew/core の bottle は install 時に attestation が検証される（手順 4 で `HOMEBREW_VERIFY_ATTESTATIONS=1` を付ける）。ソースからビルドする formula と第三者 tap は「formula の sha256 のみ」 |
| brew cask | cask に書かれた sha256 を brew が照合する。`sha256 :no_check` の cask は表で目立たせる |
| gh の拡張（precompiled） | 一時ディレクトリに asset を落として `gh attestation verify <file> --repo <o>/<r>`。無ければ「署名なし（checksum 一致）」と書き、checksums のファイルと API の `digest` に合うかを見る。手順は `gh-extension.md` |
| zeno.zsh、gh の拡張（script） | 署名は無い。表には「署名なし（commit で固定）」 |
| 固定したバージョン | `pins.md` の「手順 2」 |

署名は `check.sh` の出力を次の表で判定する。表に無い出力は要判断。

| 出力 | 署名の判定 |
|---|---|
| `検証が通った`、`provenance あり`、`mise が検証`、`bottle attestation`、`cask の sha256`、`formula の sha256`、`署名なし（checksum のみ・registry の hash のみ・commit で固定・commit の SHA で固定）` | 確認できた |
| `なし（前の版 X にも無い）` | asset の digest か checksums が一致すれば「署名なし（checksum 一致）」で確認できた（uv tool の `provenance なし` はそのまま確認できた） |
| `なし（uv と mise の本体は見送り）`、`通らない`、digest か checksums の `不一致` | 見送り |
| `前の版 X にはある`、`前の版 X を確かめられない`、`署名なし（checksum の定義も無い）`、`checksum なし`、`sha256 :no_check` | 要判断 |
| `署名を確認できない`、`差し替えの確認ができない`、`署名の情報が取れない` | `check.sh <名前>` でやり直し、それでも出れば要判断 |

一時ディレクトリは `mktemp -d` で作り、検証が終わったらファイルを消してから `rmdir` する。落とした成果物は実行しない。

#### 2-4. コード確認（GitHub compare）

全候補で現在の版から候補の版までの compare を取り、危険箇所に絞って読む。

```bash
bash "${SKILL_DIR:?}/scripts/compare-risky.sh" <o>/<r> <cur_tag> <new_tag>
```

見る箇所:
- `.github/workflows/`、特に release・publish・sign・build 系と `.goreleaser.yml`（`uses:` が SHA 固定か、外部からの `curl | sh`、`secrets.` の新しい使い方）
- install/build スクリプト（`build.rs`、`setup.py`、`install*.sh`、`Makefile`、npm の `postinstall`）
- 依存の追加（`Cargo.toml`、`pyproject.toml`、`package.json`、`go.mod` の新しい依存）
- 難読化・base64（長い base64 文字列、`eval`、`exec(`、`\x` の羅列）

- script は、変更ファイルの一覧と、workflow と `.goreleaser.yml` の差分のうち上の危険箇所に当たる行を出す。install/build スクリプト、依存の定義、`dist/` の patch は compare の全文にあるので読む
- action、script の gh の拡張、zeno.zsh は repo のファイルがそのまま実行される。`check.sh` が全ファイルの patch を compare の全文に出すので、全部読む（手で回すときは `compare-risky.sh` の 4 番目の引数に `all`）
- `check.sh` は、次の条件を全部示せた候補だけを `差分=確認済み` にする。示せない候補は、読めた範囲の結果を表に書き、判定は下の表に従う

| 対象 | 条件 |
|---|---|
| tag を版から引くもの（uv・mise 本体、mise のツール、gitleaks・Neovim・safe-chain、homebrew/core の formula） | 両方の tag がある。compare が取れる。変更ファイルが 1〜299 件。読むべきファイルの patch がそろう。候補が今の版から進んだ commit（compare の status が `ahead`） |
| commit か Release の tag をそのまま比べるもの（action、gh の拡張、zeno.zsh） | 上から「両方の tag がある」を除いたもの |
| homebrew/core の revision だけの更新 | tap で、今のバージョンと revision の `.rb` の commit に着く |
| cask、第三者 tap の formula | tag を比べるものの条件、tap で今のバージョンと revision の commit に着く、url が `https://github.com/<確認した repo>/` の下 |
| 第三者 tap の formula の revision だけの更新 | tap で今のバージョンと revision の commit に着く、url が同上 |
| 新しく入る依存、cask の revision だけの更新 | 確認済みにしない |
- ソース非公開（1password-cli、cursor など）や upstream の repo が分からないものは「コード確認不可」と書く
- brew の revision だけの更新は `brew.md`、gh の拡張と zeno.zsh のコード確認はそれぞれ `gh-extension.md`・`zeno.md` の「手順 2-4」に従う

#### 判定

| 判定 | 条件 |
|---|---|
| 更新可 | 次をすべて示せる。168 時間以上（homebrew/core の formula は、巻き込み依存を含めて経過時間を問わない）、要約に `advisory=確認済み` と `差分=確認済み` がある（例外は下の表）、候補版に advisory なし、報道を調べて無い、署名が上の表で「確認できた」、差分を読んで異常なし。1 つでも示せない候補は、見送りの条件を満たさなければ要判断 |
| 見送り | 168 時間未満（brew の候補と修正版の例外を除く）、印 `公開時刻不明`・`公開時刻不明の依存`、候補版に advisory がある、侵害報道がある、署名が通らない、危険箇所に説明のつかない変更がある |
| 要判断 | 修正版の例外、168 時間未満の cask と第三者 tap の formula（巻き込み依存を含む）、署名の表と下の表で要判断になるもの、メジャー跨ぎ、壊れた uv tool の直し、uv 管理の Python のビルドの attestation が 0 件か引けないもの、印 `基準が 168 時間未満`・`別の系統`・`前後を判定できない`・`上流の main に載っていない`（zeno.zsh の force push）・`差し替え`・`差し替えの疑い`・`付け替えの疑い`・`checksum なし`・`種類が変わる` |

複数の行に当てはまる候補は、見送り、要判断、更新可の順で先のものにする。

一緒に上がるもの（親の印 `一緒に上がる` に並ぶ依存と dependents）が「要判断」か「見送り」なら、親も同じ判定にし、判定の列にその名前を書く。個別には選べず、親と一緒に入るためである。表に出すだけで親の判定を変えないのは、自分で入れていない homebrew/core の依存の `advisory=確認済み（OSV、候補版は未確認）` と `advisory=確認不可`、`依存のメジャー跨ぎ` の印。自分で入れた別の formula のメジャー跨ぎは親にも伝える。

同じように、uv 管理の Python のビルドが「見送り」なら、それを使う uv tool の行も「見送り（Python のビルドが 168 時間未満）」にし、168 時間を超える時刻を書く。homebrew/core の依存が 168 時間未満というだけでは、依存も親も見送りにしない。

`取得失敗` と `確認の記録なし` の候補は更新可にしない。rate limit と認証エラーはエラー処理の表に従って止める。ほかの失敗は `check.sh <名前>` でやり直し（OSV の取得の失敗は `brew-collect.sh` と `collect.sh` からやり直す）、それでも失敗すれば要判断にする（取得の失敗を理由に見送りにはしない）。

advisory か差分を確認できない（`advisory=確認不可`・`確認済み（OSV、候補版は未確認）`、`差分=確認不可`）ときは次のとおり。

| 対象 | 判定 |
|---|---|
| 自分で入れていない homebrew/core の依存（dependents を含む） | ほかの条件が通れば更新可。依存も親も止めない。表の下に、名前、版、経過時間、確認できない理由を書く |
| 上以外（自分で入れた formula、cask、第三者 tap の formula、uv tool、mise のツールなど） | 要判断。表の該当の列に「確認不可」と書く |

`差分=確認不可` を「手で確認」にできるのは、`check.sh` が tag か repo を見つけられなかった候補で、正しい tag と repo を確かめて `compare-risky.sh` の出力を読み、`tip-status.sh <o>/<r> <cur_tag> <new_tag>` が `候補あり` のときだけ。cask と第三者 tap の formula は、tap の差分も読め、url が確認した repo の下にあるときに限る。確認できたものは確認済みとして扱い、表のコード確認の列に「手で確認」と書く。

### 手順 3: 表を示して承認を得る

次の列で表を出す。

| ツール | 現在 → 候補 | 経過時間 | advisory | 署名 | コード確認 | 印 | 判定 |
|---|---|---|---|---|---|---|---|

- 経過時間は `155 時間（6.5 日）` のように時間と日数を並べて書く。基準時刻も表の上に書く
- 種類（uv 本体・uv tool・uv 管理の Python・mise 本体・mise ツール・brew formula・brew cask・巻き込み依存・gh の拡張・zeno.zsh・固定したバージョン）ごとに見出しで分ける
- zeno.zsh と script の gh の拡張の行は、現在 → 候補を commit の短い sha で書く
- uv 管理の Python の行は、ツール名に `cpython-<PYVER>.<patch>+<tag>`、コード確認に「対象外（CPython のビルド）」と書く
- 候補なしのツールは載せない。`collect.sh` が「候補なし」の下に出す印は、表の下に書く。見送りは理由を判定の列に書く
- 新しく入る依存は、現在の列に「新規」と書く
- 差分を確認できなかった依存と formula は、表の下にまとめて書く
- 表のあとに AskUserQuestion で承認を取る。最初の質問の選択肢は「更新可だけ実行」「更新可と要判断を選んで実行」「やめる」
- 「要判断を選んで実行」なら、要判断の項目を multiSelect で選ばせる。選択肢が 1 つだけの問いを作らないよう、AskUserQuestion の上限（1 問に選択肢 2〜4 個、1 回に 4 問）の中で項目を問いに均等に分け、4 問を超える分は次の呼び出しで聞く（全体で 1 件なら、変えるか既定のままかの 2 択にする）
  - 親の選択肢の label には、一緒に上がるもののうち要判断の名前も書く。親を選ぶと、個別に選ばなくても一緒に上がる
  - 選択肢の label には、選んだときに起きることを書く（`node: 24.1.0 に上げる`、`ruff: 入れ直す` など）。選ばなかった項目が既定（上げない、入れ直さない）になる向きにそろえる
- AskUserQuestion が使えないセッション（ワーカーなど、tool が無いか deny される）では、表と、同じ選択肢を本文に書いて止まる。プロンプトやルールに承認を求める方法があればそれで出す。承認の答えが届くまで手順 4 に進まず、表を出したことを承認とみなさない

### 手順 4: 承認分だけ更新する

順序と失敗時の扱い:
- uv 本体 → mise 本体 → mise ツール → brew → uv tool → gh の拡張 → zeno.zsh → 固定したバージョンの順に 1 つずつ実行する
- gh の拡張を brew のあとにするのは、gh 本体が brew の formula で、拡張を入れる gh を先に上げておくため
- uv tool を最後にするのは、mise の Python を参照したままの tool が mise の更新で壊れることがあるため。mise の python を更新したら、手順 1 の uv tool の一覧を取り直し、壊れたものを表に足して承認を取り直す
- どれかが失敗したら、エラー処理の表の「更新コマンドの失敗」に従う

mise のツール、zeno.zsh、固定したバージョンのどれかを承認したときは、mise ツールの前に dotfiles の worktree を origin/main から作る。

```bash
br=chore/local-tools-$(date +%Y%m%d-%H%M)
WT=~/.herdr/worktrees/dotfiles/${br//\//-}
printf 'br=%q\nWT=%q\n' "$br" "$WT" > "$TMPDIR/local-tools-state.sh"
git -C ~/dotfiles worktree add -b "$br" "$WT" origin/main
```

| 対象 | コマンド |
|---|---|
| uv 本体 | `uv self update <version>` |
| mise 本体（standalone） | `mise self-update -y <version>` |
| mise ツール | `. "$TMPDIR/local-tools-state.sh"; : "${WT:?}"; (cd / && MISE_GLOBAL_CONFIG_FILE="$WT/configs/mise/config.toml" mise use -g <tool>@<version>)`（ツールごと） |
| brew formula | `HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_VERIFY_ATTESTATIONS=1 brew upgrade --formula <names>` |
| brew cask | `HOMEBREW_NO_AUTO_UPDATE=1 brew upgrade --cask <names>` |
| uv tool の前準備（安定版の Python） | `uv.md` の「手順 4: uv tool の Python をそろえる」を参照 |
| uv tool（印 `== 固定`、`メジャー跨ぎ` の行も） | `uv tool install '<name>==<cand>' --managed-python --python <PYVER> --exclude-newer <cutoff>` |
| 壊れた uv tool、印 `mise の Python` の uv tool | `uv tool install '<name>==<cand>' --reinstall --managed-python --python <PYVER> --exclude-newer <cutoff>`。receipt の index が uv の設定と違うときは `--default-index <url>` を付ける |
| gh の拡張 | 今のディレクトリを外に移してから `gh extension install <o>/<r> --pin <tag か sha>`（拡張ごと）。コマンド、確かめ方と失敗時は `gh-extension.md` の「手順 4」 |
| zeno.zsh | `git -C ~/.local/share/zeno checkout --quiet --detach <cand>` が通ってから、`$WT/install.sh` の `ZENO_COMMIT` を `cand` の 40 桁の sha に Edit で書き換える（checkout が失敗したら書き換えずに止める） |
| 固定したバージョン | `pins.md` の「手順 4」 |

- `<cutoff>` は `collect.sh` の先頭の「168 時間前」の時刻をそのまま渡す。`"7 days"` だと、承認を待つ間に 168 時間を超えた版が、確認しないまま入る
- uv tool は確認したバージョンを `==` で入れる。範囲の指定や `uv tool upgrade` は、post リリースや次のメジャーなど確認していないバージョンを入れることがある
- `uv tool install` は指定し直したものだけを入れる。先に `$(uv tool dir)/<name>/uv-receipt.toml` の `requirements` を読み、tool の `extras` は `'<name>[<extra>]==<cand>'` に、2 件目以降は `--with <指定>` に引き継ぐ
- uv tool の呼び方は `uv.md` の「手順 4」に従う。mise の config の書き換えと推移的な依存の扱いは `mise.md` の「手順 4」に従う

### 手順 5: worktree で commit、push、PR と報告

worktree を作らなかった（mise のツール、zeno.zsh、固定したバージョンのどれも上げなかった）ときは 3 だけを行う。

1. `git -C "$WT" status --short` が、承認して書き換えたファイルだけであることを確かめ、目的ごとに別に commit する（変わっていないものは飛ばす）。zeno.zsh と `pin:nvim` の両方で `install.sh` を変えたときは、`chore(deps): zeno.zsh と固定したバージョンを更新` の 1 つの commit にする

```bash
. "$TMPDIR/local-tools-state.sh"; : "${WT:?}"
git -C "$WT" add configs/mise/config.toml && git -C "$WT" commit -m "chore(mise): ツールバージョンを更新"   # mise を上げたときだけ
git -C "$WT" add install.sh && git -C "$WT" commit -m "chore(zeno): zeno.zsh を <cand の短い sha> に上げる"   # zeno.zsh を上げたときだけ
git -C "$WT" add <pins.md の表のファイル> && git -C "$WT" commit -m "chore(deps): 固定したバージョンを更新"   # 固定したバージョンを上げたときだけ
git -C "$WT" push -u origin HEAD
```

2. PR を作る。本文は `~/.claude/pull_request_template.md` の見出しに従い、表の全文は貼らず、要点だけを書く

- Summary: 基準時刻、上げた mise のツール、zeno.zsh、固定したバージョン、7 日ルールと侵害の確認を通したこと
- Test plan: 手順 4 の実行結果と、差分がバージョン（と checksum、SHA）だけであること
- Review focus: 要判断で決めたもの、見送ったものと理由
- Merge and release notes: merge のあとに手順 6 を回すまで、mise の新しい版は効かないこと（入ってはいる）

```bash
gh pr create -R capytan/dotfiles --base main --head "$br" --title "chore: ローカルツールを更新する" --body-file "$TMPDIR/local-tools-pr-body.md"
```

3. 更新したもの、見送ったものとその理由、失敗したものを表で報告する。PR を作ったなら完全な URL と `br`・`WT` を書き、merge のあとに手順 6 を回すことを伝える

### 手順 6: merge のあとに本体を pull する

持ち主が PR を merge したと伝えたら回す。`$TMPDIR/local-tools-state.sh` が無い（別の会話や再起動のあと）ときは、報告に書いた `br`・`WT` で書き直す。

先に、PR が merge されたことと本体の状態だけを見る。`MERGED` でないとき、本体が main でないときは、ここで止めて報告する（下に進むと worktree を消す）。

```bash
. "$TMPDIR/local-tools-state.sh"; : "${WT:?}"
gh pr view "$br" -R capytan/dotfiles --json state,headRefOid,files --jq '"\(.state) \(.headRefOid)", .files[].path'
git -C ~/dotfiles status --short --branch
```

両方を満たしたら pull し、PR の中身と同じになったか、上げた版が入っているかを見る。`pull --ff-only` が止まったらエラー処理の表に従う。

```bash
git -C ~/dotfiles pull --ff-only
git -C ~/dotfiles diff --quiet <headRefOid> HEAD -- <上の gh pr view で出たファイル> && echo SAME-AS-PR
(cd / && mise ls --global --missing)
```

- `SAME-AS-PR` が出なければ（merge のあとに main の同じファイルがまた変わった）、片付けずに報告する
- `mise ls --global --missing` が空なら、上げた版は手順 4 で入っていて、pull で効くようになった。出たツールがあれば報告する

ここまで通ったら片付ける。merge commit を pull してあるので `branch -d` で消せる。

```bash
. "$TMPDIR/local-tools-state.sh"; : "${WT:?}"
git -C ~/dotfiles worktree remove "$WT"
git -C ~/dotfiles branch -d "$br"
```

## エラー処理

| 状況 | 対応 |
|---|---|
| `gh api` が rate limit や認証エラー | `gh auth status` を確かめるよう伝えて止める。公開日・advisory が取れないまま判定しない |
| PyPI・GitHub で公開日が取れない | その候補は「見送り（公開日不明）」 |
| `safe-chain` が見つからない | uv tool の更新を止めて報告する |
| `mise self-update` が brew 管理を理由に断る | mise を brew の流れに移し、`brew upgrade --formula mise` を候補として表を出し直す |
| 更新コマンドの失敗 | エラーを原文のまま伝え、以降の更新を止める。それまでに済んだ mise のツールと zeno.zsh の変更は worktree に残っているので、手順 5 で PR にしてから報告する（入ったツールの版がどこにも固定されないまま残るのを防ぐ） |
| 本体が main でない（`NOT-MAIN`） | ブランチを切り替えず、本体の変更も捨てずに止めて報告する |
| `worktree add` が「already exists」で止まる | 同じ名前のブランチ・worktree と PR の状態を `gh pr list -R capytan/dotfiles --head "$br" --state all` で見て報告する。ブランチと worktree は消さない |
| `pull --ff-only` が止まる | 本体の変更を `git -C ~/dotfiles status` で見て報告する。変更は捨てない |
