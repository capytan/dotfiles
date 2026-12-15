---
name: why
description: 「なぜこうなっているか」に、コードからの推測でなく記録（commit、PR の議論、Issue、ADR、インシデントの記録、CloudTrail・AWS Config の履歴）から、出所つきの引用で答える。「なぜこう作った」「なぜこれを選んだ」「この値の理由」「誰がいつ変えた」「この設計の経緯」と聞かれたとき、regression や postmortem で経緯を追うときに使う。今どう動くか（how）や、「なぜテストが落ちる」のような今の不具合の原因の調査には使わない（`engineering-principles` の bug-fix を使う）。
---

# why

記録から答える。コードからではない。

1. 対象を入れた commit と PR を探す（`git log -S`、`git log -L`、`git blame`、`gh pr view`）。PR の本文とレビューのスレッド、リンクされた Issue・ADR・チケットを読む。その後の変更は、`git log -L` で対象の行に絞り、問われている値や設計を変えた commit だけを読む。理由を引用できたら、それより古い記録は追わない
2. 記録が薄ければ、ほかの源を見る。Wiki、ADR、インシデントの記録、読める範囲の Slack や Notion。AWS のリソースで IaC の外で変わった疑いがあれば、CloudTrail の `LookupEvents` と AWS Config の設定履歴で、いつ誰がどう変えたかを見る

## 返すもの

3 つに分けて書く。

- 理由: 書いた人の言葉の引用と出所（commit の SHA と件名、PR・Issue の完全な URL、イベントの時刻）
- 推測: 自分の推測と、何からそう推測したか
- 記録に無いこと: 記録が答えていないこと。誰も理由を書いていないことも答え

理由が今も成り立つかを聞かれたら、当時の前提と今の状態の差を 1 行で書く。
