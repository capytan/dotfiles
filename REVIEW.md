# Review guidelines

## 失敗の意味

このリポジトリで重い失敗は、Claude Code の hook のゲートが黙って抜けること。次を重い指摘として扱う。

- `configs/claude/hooks/pretooluse-validate-command.sh` の deny / ask が、これまで止めていたコマンドを通すようになる
- hook が fail-open になる（`onFailure: "block"` や timeout の削除、`jq` が無いときに通る）
- `configs/claude/settings.json` の deny / ask の削除や緩和、`permissions.allow` に広い `Bash(...)` を足す変更
- テストの削除、期待値を緩める変更（特に `rule 0: bypass 回帰`）
- 秘密（鍵、トークン、`.env`）の読み書きを許す変更

## 書き方

- 指摘にはファイルと行を付ける。付けられない主張は書かない
- 動かして確かめたことと、読んで推測したことを分ける

## 見ないもの

- CI が検査すること（hook のテスト、gitleaks、editor-settings の同期）
- フォーマットと好みの書き換え

## nit

nit は 5 件までにする。超える分は、重要度の高い 5 件を残して捨てる。
