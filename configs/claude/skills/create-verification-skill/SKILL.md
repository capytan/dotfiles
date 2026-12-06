---
name: create-verification-skill
description: プロジェクトに、利用者と同じ経路でアプリ（Web UI、CLI、API、Terraform・CDK）を動かして振る舞いを証明する手順のスキル `verify-<app>` と feature map を生成し、1 周走らせてから渡す。既にある verify スキルの見直しもする。「verify skill を作って」「このリポジトリで動作を証明する手順が無い」「変更を自分で確かめられるようにして」「verify スキルを見直して」と言われたときに使う。アプリを 1 回起動して見るだけなら `run` を使う。
---

# create-verification-skill

生成するのは、次のエージェントが読む手順。初見で、作業の途中で、アプリを見たことが無いエージェントが読む前提で書く。

## 1. リポジトリに聞く

コードベースから答え、観察できないことだけをオーナーに聞く。

- 表面: 利用者が触るのは何か（Web UI、CLI・TUI、desktop、API、mobile、library）。複数あれば主なものを選び、ほかは書いておく
- 起動: ローカルでどう動かすか。リポジトリの文書にある dev のコマンド（package の scripts、Makefile、README）を優先する。port、環境変数、seed、認証も
- 操作: エージェントが機械的に動かす手段。既存の harness（Playwright・Cypress の spec、expect の script、PTY の helper、curl できる endpoint、debug port）を先に探す。無ければ、Web と Electron は playwright プラグインの browser ツールか Playwright の CLI、CLI・TUI は tmux か PTY、サービスは HTTP
- 観察: 証拠にできるもの。スクリーンショット、ARIA の snapshot、ターミナルの記録、応答の body、ログ、exit code、DB の状態
- 隔離: 2 つのインスタンスを同時に動かせるか（port、data dir、profile）。できなければ生成物にそう書く。共有のインスタンスを二重に動かしてオーナーの session を壊すより、断るほうがよい

checkout がそのままでは build も起動もできなければ、生成の前に直すか、正確に報告する。壊れた土台で書いた手順は間違った手順を教える。起動を止めている無関係な不足（API が配信しない static dir、sample の config）は、検証の足場と明記して生成物の中で作り、Cleanup で消してよい。

Terraform・CDK のリポジトリは環境が常に動いていて Launch が無いので、2 以降を [references/iac-variant.md](references/iac-variant.md) の節で生成する。

## 2. 生成する

`.claude/skills/verify-<app>/SKILL.md` を書く。frontmatter は `name: verify-<app>` と、アプリ名・表面・使うときを書いた `description`（frontmatter が無いとスキルとして登録されない）。アプリの節は次の 6 つ（IaC の変種の節は references/iac-variant.md が定める）で、全部を 1 で見つけたものに根ざして書き、placeholder を残さない。

- Launch: 検証用に起動する正確なコマンドと、使える状態になった印（ログの行、prompt）。空の data dir から migration と seed を含めて使える状態に届くこと。プロセスが応答するだけでは使える状態でない（DB の health check は init の script の途中でも通る）。teardown も書く。短命の CLI・TUI は保つサーバーが無いので、build か install を 1 回してから、drive ごとに隔離した PTY か tmux の session を立てる
- Doctor: 「このインスタンスは動かす価値があるか」に答える読み取りの確認 1 つ。プロセスが上がっている、正しいバージョンと build、port の持ち主が自分、認証が有効。何かおかしいと思ったら最初にこれを打つ
- Drive: このリポジトリの本物の selector とコマンドでの手順。例ではなく実物を書く。座標やタブの順でなく、安定した取っ手（ARIA の label、data 属性、prompt の文字列、route）を使う
- Evidence: 証拠に何を取り、どこに置くか。基準も書く。利用者の本物の経路を通す（内部の setter やテスト専用の endpoint でない）。操作と結果の状態を取る（最後の画面だけでない）。見えるものと一緒に副作用（書かれたファイル、入った行、送られたメッセージ）を確かめる。mock は、本番でも境界が外部を隔てている場所だけ。安全な経路が dry-run やテストモードなら、名前を信じず、何を飛ばすかを観察（ファイル、network、git の ref）で確かめる。network に出たり browser を開いたりする dry-run もある。否定の結果（拒否された、表示されない）は、同じ client で肯定の対照が通ることと並べて示す。client 側の設定でも同じ失敗は起きる
- Cleanup: その run が立てたインスタンスの片付け。プロセス名で kill せず、自分が立てたものを kill する。消すのはインスタンスと scratch の状態で、証拠は消さない。証拠が残る場所を名指しする
- Helpers: 同梱する script は実行可能にし、呼び方を本文に書く。読む人が中身を解読しないと使えない helper は helper でない

## 3. feature map を種まきする

`.claude/skills/verify-<app>/features/README.md` と、見つけた利用者向けの機能ごとに 1 ファイルを作る。最初は route、コマンド、メニュー、文書から上位 3〜5 個。形は [references/feature-map-example/](references/feature-map-example/) の README の索引と機能ごとのファイルに合わせる。

各ファイルは利用者の視点で、何の機能か、どう届くか、harness でどう動かすか、どの観察できる終わりの状態が動く証拠かに答える。H2 は `Sub-features`、`How to get to it (user POV)`、`Driving it with <harness>`、`Gotchas` の 4 つ。

seed に journey の前提が無ければ、その journey は失敗と報告し、理由をその機能の `Gotchas` に書く。通すために journey を弱めない。map はリポジトリの検証の正で、便利な entry point 1 つだけを動かした証明は、map にほかの entry point があれば不完全。

## 4. 渡す前に自分で 1 周する

生成した手順どおりに、Launch、Doctor、map の 1 つの機能の Drive（1 つで足りる。残りは後の run が map で回す）、Evidence、Cleanup を通しで 1 回走らせる。Cleanup の後に、証拠が名指しの場所に残っていることを確かめる。証拠を消す Cleanup はこの段で不合格。

落ちたら直し、失敗した回のあとも生成した Cleanup を走らせて、プロセスと port を残さない。一度も走らせていない生成物は draft で、成果物でない。

本物の対象の代わり（fresh な VM の代わりの container、remote の代わりの local）で確かめたなら、代わりがやって本物がやらない setup を全部列挙する。それらは本物で 1 回走らせるまで未確認と書く。

## 5. 保守の節を書く

生成物の末尾に「保守」の節を置き、次を書く。

- 機能を足した・消した PR では、同じ PR で `features/` を直す
- 定期の見直しは `create-verification-skill` の「保守の pass」を走らせ、結果は `clean` / `changed` / `blocked` のどれか 1 つ

## 6. 保守の pass（既にある verify スキルを直すとき）

「verify スキルを見直して」と頼まれたら、生成でなくこの pass を走らせる。直してよいのは検証スキルのディレクトリ（SKILL.md、`features/`、持っている script）だけで、製品のコードは触らない。map にある振る舞いをアプリがもうしないなら、文書の drift（map を直す）か製品の regression（報告する。文書で隠さない）のどちらか。

1. 対象を決める。Drive の節と feature map を持つ `.claude/skills/verify-*/`。以降は生成物が持つ節に従う。複数あればどれかを聞き、無ければ 1 から生成する
2. 索引を整える。`features/README.md` と同じディレクトリのファイルを突き合わせ、抜け、余り、重複、死んだ項目を直す
3. source を読む。機能ファイルごとに読み取りだけの subagent（Explore）を 1 つのメッセージで並列に立て、「利用者向けのこの機能は source でどう動くか」、drift の疑い（引用つき）、live で確かめる手順 1 つを返させる。subagent はアプリを動かさず、ファイルを編集しない
4. live の pass。source がきれいに見えても必ず行う。動かすのは自分だけで、Launch の節があればその起動のしかたに従う。全機能を最低 1 回動かす。最初の drive の前と、失敗した drive の後に Doctor を打つ。証拠はどの Cleanup の後も名指しの場所に残っていることを確かめる。届かない機能は、足りない前提（認証、権限、OS、外部の状態）と試した経路を書いたときだけ `verified-unreachable` にする
5. 仕分ける。利用者視点の説明が違う・足りないなら文書の drift で直す。動いている振る舞いを harness が動かせないなら harness の穴で直し、直した harness は live で動かし直す。アプリが本当に壊れているなら製品の穴で、報告し、この PR に入れない
6. 結果を 1 つ返す。`clean`（全機能を source と live で確かめ、出すものが無い。PR なし）、`changed`（確かめた修正の PR 1 本）、`blocked`（何で止まったかを正確に）

## 止まる条件

- 起動に秘密の値（API キー、本番の credential）が要り、ローカルの設定に無いときは、生成物に要る値の名前だけを書き、値を聞かずに止まる
- 共有のインスタンス（staging など）しか無く隔離できないときは、Drive を読み取りだけにし、書き込みの journey はオーナーの手と書く
