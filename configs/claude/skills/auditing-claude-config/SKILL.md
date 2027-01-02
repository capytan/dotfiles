---
name: auditing-claude-config
description: Claude Code の 6 層（CLAUDE.md、rules、skills、hooks、subagents、verifiers）の設定を、プロジェクトの規模に合わせて点検し、症状の原因になっている層を見つける。「ルールが無視される」「hook が動かない」「MCP に繋がらない」「スキルが発動しない」「context が重い」「Claude Code の設定を点検して」等で発動する。設定ファイル 1 本ずつの品質を見るなら `claude-config-reviewer` を使う。
allowed-tools: Bash, Read, Agent
---

# Claude Code の設定の点検

`CLAUDE.md → rules → skills → hooks → subagents → verifiers` の 6 層を、プロジェクトの規模に合う要求だけで点検する。症状を言われたら、その症状に関わる層を先に見る。

## 1. 集める

```bash
bash "${CLAUDE_SKILL_DIR}/scripts/collect.sh"
```

全体の出力は `=== SECTION ===` の見出しで区切られ、認証情報らしい値を `[REDACTED]` にして、本人だけが読める実行ごとのファイルに書かれる。標準出力にはそのパス（`output:`）と TIER METRICS だけが出る。`(unavailable: ...)` の節は集められなかっただけで、指摘にしない。

## 2. 規模を決める

| 規模 | 目安 | 期待する構成 |
|---|---|---|
| SIMPLE | 500 ファイル未満、1 人、CI なし | CLAUDE.md だけ。スキル 0〜1 本、rules 無し、hook は任意 |
| STANDARD | 500〜5,000 ファイル、少人数か CI あり | CLAUDE.md と rules 1〜2 本、スキル 2〜4 本、基本の hook |
| COMPLEX | 5,000 ファイル超、複数人、複数言語、CI | 6 層そろえる |

規模より上の要求を当てない。`project_files` は `git ls-files` の数で、git の外では `.git`、`node_modules`、`dist`、`build` を除くファイルの数で、5,000 を超えたら数えるのをやめる。規模が実感と違えば数え直す。

## 3. 読む

SIMPLE はサブエージェントを起こさず、出力ファイルを自分で読み、基本の設定の検査を優先する。

STANDARD と COMPLEX は 2 体を 1 つのメッセージで並べて起こす。プロンプトは `agents/agent1-context.md`（CLAUDE.md、rules、skills、MCP、スキルのセキュリティ）と `agents/agent2-control.md`（hooks、allowedTools、会話の記録から見える振る舞い）の全文に、規模と出力ファイルのパスを足したもの。中身は貼らない。

## 4. 報告する

```markdown
## 設定の点検: <プロジェクト>（<規模>、<ファイル数> ファイル）

### 通った検査
規模に関わる検査だけ、5 行までの表（検査 | 内容）

### 今すぐ直す
ルールの違反、done の条件の欠け、危険な allowedTools、MCP の context が 12.5 % 超、必要なパスへの `Access denied`、キャッシュを壊す設定、セキュリティの指摘

### 近いうちに直す
別の層に置くべき CLAUDE.md の中身、無い hook、長すぎる description、1 層だけで守っている重要なルール、モデルの切り替え、verifier の穴、subagent の権限の穴、スキルの構造

### 余裕があれば
足せるパターン、古い項目、global と local の置き場所、context の整理、HANDOFF.md、スキルの呼ばれ方の調整、出どころの不明なスキル
```

3 つの指摘の節が空なら「問題なし」の 1 行にする。最後に、どの層から直すか（global の CLAUDE.md / local の CLAUDE.md / hooks / skills）を聞く。承認の無い修正はしない。
