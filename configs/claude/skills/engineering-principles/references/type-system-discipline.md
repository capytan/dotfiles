# 型で不正な状態を拒ませる

あり得ない状態、取り違えた primitive、扱っていない変種を、コンパイラが拒むようにする。

- 意味のある primitive に brand を付ける。同じ primitive の型で意味の違う引数が 2 つあれば、それぞれに型を与え、作るときに 1 回 validate する
- 外部のデータは parse するまで型が無い。JSON、RPC の payload、CLI の引数、設定、環境変数、DB の行は、境界の parse の関数を通して typed model にする
- 型は正の schema から導く。schema のファイルが形を持っているなら、並行の型を手で書かずにそこから導く
- 変種は全部扱う。switch の default で網羅を検査し、変種が増えたらコンパイルで落ちるようにする

TypeScript の構文は `typescript-best-practices` を読む。
