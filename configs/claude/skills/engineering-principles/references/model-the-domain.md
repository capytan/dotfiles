# domain をデータ構造に置く

domain を条件分岐に散らさず、データ構造に置く。合う構造は不正な状態を表せなくし、分岐を消す。

- 散らばった boolean や phase の判定の代わりに state machine
- ばらばらの引数の代わりに typed model
- ファイルをまたぐ分岐の代わりに map、registry、discriminated union
- その場しのぎの変更の代わりに reducer
- アクセスの経路が求めるなら index、queue、正規化した collection

無理に当てない。形がはっきりしていて、局所的で、増えそうにないなら退屈なコードのままにする。分岐も不正な状態も消さずに間接参照だけを足す抽象は疑う。

これを飛ばした徴候: 機能を足すたびに if/else が 1 本増える。最初の boolean と同期させないといけない 2 つ目の boolean ができる。
