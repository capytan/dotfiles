---
name: claude-config-reviewer
description: Claude Code の設定ファイル（CLAUDE.md、`.claude/rules/*.md`、SKILL.md、agent の定義）を 1 本ずつ references の基準に照らして読み、問題点と、消す・移す・直すの案を指摘の一覧にする。「CLAUDE.md をレビューして」「このスキルを見直して」「agent の定義を改善して」「設定ファイルの品質を見て」等で発動する。基準を作り直すのは「基準を更新して」と頼まれたときだけ。動かなくて困っているとき（ルールが無視される、hook が動かない、MCP に繋がらない、スキルが発動しない）は `auditing-claude-config` を使う。
allowed-tools: Read, Edit, Glob, Grep, Bash, Agent, WebSearch, WebFetch
---

# Claude Code の設定ファイルのレビュー

基準は `${CLAUDE_SKILL_DIR}/references/` にあるものを正にする。cwd はレビューする側のリポジトリなので、references と agents は必ずこの絶対パスで読む。

基準を作り直すのは、利用者が「基準を更新して」「best practice を調べ直して」と頼んだときだけで、手順は `references/refresh.md`。それ以外は今の references を使い、`grep -h '^last_updated' "${CLAUDE_SKILL_DIR}"/references/*.md | sort | head -1` が 30 日より古ければ報告の末尾に 1 行書く。

## 1. 対象を集める

利用者が範囲を言えばそれに従う。言わなければ次を集め、CLAUDE.md（rules を含む）、SKILL.md、agent の 3 つの pool に分ける。

```bash
find . -maxdepth 5 \( -name CLAUDE.md -o -name CLAUDE.local.md -o -path '*/.claude/rules/*.md' \) -not -path '*/node_modules/*' 2>/dev/null
find . -maxdepth 5 -name SKILL.md -not -path '*/node_modules/*' 2>/dev/null
find . -maxdepth 3 -path '*agents/*.md' ! -path '*/skills/*/agents/*' 2>/dev/null
```

`~/.claude/CLAUDE.md`、`~/.claude/rules/*.md`、`~/.claude/skills/*/SKILL.md`、`~/.claude/agents/*.md` も足す。frontmatter に `metadata:` があるスキルは `gh skill` が管理していて手で直さないので、`grep -l '^metadata:' <SKILL.md の一覧>` で拾って対象から外す。

## 2. pool ごとにサブエージェントで読む

空でない pool ごとに 1 体、1 つのメッセージに並べて起こす。プロンプトは `agents/assessor.md` の全文に、pool の名前（`claude-md`、`skill`、`agent`）、対象のパスの一覧、`.claude/settings.json` の hook の有無などの集めた事情を足したもの。assessor の中の `${CLAUDE_SKILL_DIR}` は展開した絶対パスに置き換える（サブエージェントは展開しない）。

サブエージェントが落ちたらその pool を「評価できなかった」として続ける。

## 3. 報告する

修正の前に必ず出す。assessor の指摘をファイルごとに並べ、`references/cross-artifact-checks.md` の検査を全部かけて横断の指摘を足す。

```markdown
## 設定ファイルのレビュー

対象: N 本（CLAUDE.md: n、SKILL.md: n、agent: n）。基準の日付: YYYY-MM-DD

### <ファイルのパス>
- [Critical|Major|Minor] L<行>: <問題点>。<消す・移す・直す の案>（<基準の名前>）
- 残す: L<行>: <基準に当たるが残す理由>

### 横断の指摘
- [重さ] <検査の名前>: <問題点と関わるファイル>。同じ決まりが 2 か所以上にあれば、どこを正にするか

### 評価できなかったもの
- <パスか pool>: <理由>
```

点数と等級は付けない。指摘の無いファイルは「指摘なし」の 1 行にする。評価できなかったものが無ければ、その節を消す。

## 消す案の出し方

CLAUDE.md、rules、SKILL.md の指摘で「消す」案を出すときは、ファイル単位でなく主張ごとに次の 3 つに分ける。

- コードや型の言い直し（package scripts や linter が既に示すことを含む）: 消す
- 機械で強制できる: 型、lint、テスト、hook に置き換える案を出す。置き換えた検査が実際の違反で落ちることを確かめてから、文を丸ごと消す。同じ決まりの文を検査の隣に残さない
- 判断: 残す。常時読まれる root のファイルには、検査で拾えない決まりだけを短く残し、作業ごとの判断はスキルか path 指定の rules に移す

読んでいないコードへの推測だけを根拠に、運用、runtime、security の決まりを消す案は出さない。実際に強制するコードがあり、通ってから消す。

## 4. 直す

利用者が承認した指摘だけを直す。

- 直すのは指摘の箇所だけで、ついでの整理をしない。書き手の文体と構成を保つ
- 1 件ずつ、ファイルと節と行数の増減を示してから Edit する。50 行より短いファイルは直した全文、長いファイルは diff を見せる
- SKILL.md と agent は frontmatter を保つ。`name` を変えるなら、ディレクトリ（スキル）かファイル（agent）の改名も要ると書く
- CLAUDE.md の 30 行を超える節は、`.claude/rules/`、スキル、hook のどこへ移すかを `references/claude-md-modularization-guide.md` で決め、移す先のファイルも示す
