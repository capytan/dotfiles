---
name: engineering-principles
description: コードの設計・構造・検証の決まりの索引。当てはまる行の葉（references/）を開いてから手を動かす。関数やモジュールの境界をまたぐ変更、状態を持つロジック、外部のデータを受ける境界、retry される処理、テストを書く・残す判断、refactor、性能の改善、同じ前提の修正が 2 回落ちたときに使う。「どう設計する」「この形でいい？」「refactor して」「テストどう書く」「速くして」と頼まれたときも使う。設定ファイルだけの変更や 1 行の修正には使わない。設計の選択肢を広げるなら `superpowers:brainstorming`、ADR を書くなら `architect` の agent を使う。
---

# engineering-principles

頼まれた変更の形を決めるときの決まり。範囲は頼まれたもの（`~/.claude/CLAUDE.md` の Scope of changes）で、ここで見つけた範囲の外の作り直しや削除は、直さずに follow-up として返す。

当てはまる行に葉があれば、`references/` のその葉を全部読む。葉の無い行は、その 1 行が全部。

## 設計（書く前）

- 先にデータの形。型と構造を決め、主な経路に合わせる。足場（CI、テスト、共有の型）を先に置く。[foundational-thinking](references/foundational-thinking.md)
- 境界をまたぐ変更は、変更が触る仕組みを全部たどってから、形（型、signature、モジュールの境界）を 2 つ描き、状態の持ち主が 1 つ、やり方が 1 つ、呼ぶ側が知ることが最も少ないものを選ぶ。並列の subagent で形を出す手順は `codebase-design` の Design It Twice
- 新しい要件は、最初からあった前提として設計に入れる。継ぎ足しで回避策が繰り返されるなら作り直す
- 分岐が増える、同じ形の仮定がファイルをまたぐ、boolean が 2 つ同期しているなら、構造（state machine、typed model、table、reducer）に置く。[model-the-domain](references/model-the-domain.md)
- 実験で決められる選択は聞かずに、scratch で使い捨ての prototype を作って観察で決める。製品や好みの選択だけをオーナーに残す
- 利用者は成果を使う人（UI なら end user、library なら import する人、次に保守する人）。実装の都合より利用者の体験を選び、数を減らして磨いて出す

## 構造（書くとき）

- 最小の diff。消せるものを先に消し、1 つの選択は 1 か所に置く。転送するだけの層、one-caller の wrapper、推測の validator を足さない
- 境界で validate・parse して domain の型にし、中では型を信じる。業務ロジックは framework に依らない純粋な関数に置く。[boundary-discipline](references/boundary-discipline.md)
- 型で不正な状態を書けなくする。TypeScript の構文は `typescript-best-practices`。[type-system-discipline](references/type-system-discipline.md)
- 読む人の負荷（たどる層の数と、頭に持つ可変の状態）を減らす。[minimize-reader-load](references/minimize-reader-load.md)
- 落ちて再実行される操作は、何回走っても同じ状態に収束させる。[make-operations-idempotent](references/make-operations-idempotent.md)
- 新しい内部 API を入れるなら、呼ぶ側を移して古い API を同じ変更で消す。互換の層を残さない。外部の利用者がいる API は除く
- 同時に動くものが同じファイル・key・ブランチを書くなら、先にアクターごとに分ける。lock は共有の書き込み先が本当に不変条件のときだけ

## 検証（出す前）

- 実物で確かめる。機能を走らせる、実際の値を読む、diff を見る。「コンパイルが通った」や自己報告は証拠でない（`superpowers:verification-before-completion`）。確認は再実行できる script にする
- テストは利用者が観察できる振る舞いを assert する。[test-behavior-not-implementation](references/test-behavior-not-implementation.md)
- bug は再現してから、症状でなく最初に間違った場所を直す。手順は `superpowers:systematic-debugging`。同じ前提の修正が 2 回落ちたら前提を疑う。[attack-the-premise](references/attack-the-premise.md)
- refactor は先に振る舞いの契約を固定する。[refactoring-pin](references/refactoring-pin.md)
- 複数の単位の作業は、1 単位ごとに確認してから次へ進む。commit は、失敗するテスト → 修正、引き算 → 作り直し、baseline → 変更の順に並べる
- 性能は速くする順に試す。[perf-order](references/perf-order.md)。測った数字を出す前に `explain-the-number`
- 同じ指摘を 2 回受けたら、文章でなく構造・型・lint・テストにする。手順は `correct`
