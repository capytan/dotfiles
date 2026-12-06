---
name: typescript-best-practices
description: TypeScript を書く・直す・レビューの指摘を直すときに読む書き方の決まりの表。discriminated union、branded type、構成的なモデリング、unknown、schema から型を導く、as を使わない、narrowing の順、exhaustiveness、satisfies、境界での validation、object 引数、本物のテスト、構造化ログ。CDK の TypeScript にも使う。レビューそのものは `typescript-reviewer` の agent を使う。
paths: ["**/*.ts", "**/*.tsx"]
---

# typescript-best-practices

言語に依らない原則は `engineering-principles` の type-system-discipline と boundary-discipline の葉にあり、この表はその TypeScript の構文。例は [references/patterns.md](references/patterns.md)。

| 決まり | 要点 |
|---|---|
| discriminated union | 変種は `kind` のリテラルの判別子で表し、あり得ない状態を表せなくする。optional の field の袋にしない |
| branded type | primitive に `& { readonly __brand: "X" }` を付けて取り違えられなくする。境界で 1 回 validate する。brand は検証する type guard（`input is AgentId`）から得て、`as` からは得ない |
| 構成的なモデリング | 不正な値を作れない形で組む。非空は `[T, ...T[]]`、偶数長は `[T, T][]`、範囲は `start` と `duration`（`duration` が非負であることは型で表せないので、境界の validate か brand で守る）。実行時の guard でも、refinement type への願いでもない |
| 最も単純な全域の型 | 全部の操作が全域なら `T[]` のまま。緩い型が `!`、cast、「起きないはず」の throw を強いる場所だけ `NonEmpty<T>` に強める |
| `unknown` > `any` | 外部のデータは `unknown` |
| schema を guard より先に | property ごとの type guard を手で書く前に、リポジトリの runtime schema のライブラリを使い、`z.infer` などで schema から型を導く |
| `as` を使わない | `as` は実行時の crash の予約。cast は validate の後だけ |
| narrowing の順 | 判別子の switch > `in` > `typeof`・`instanceof` > 自作の type guard > `as` |
| type guard | 主張を本当に検証する。嘘の guard は `as` より悪い（安全そうな名前の裏に bug が隠れる）。名前は `isX`・`hasX` |
| exhaustiveness | default に `const _exhaustive: never = x;` を置き、変種が増えたらコンパイルで落ちるようにする |
| `satisfies` > `as` | リテラル型を広げずに値を検証する |
| 境界で validate | データが入る場所で parse して名前のある domain の型にする。`Record<string, unknown>`（どう書いても）はその parse で止まる。中では型を信じる |
| 既存の型から導く | 新しい interface を書く前に `Pick`・`Omit`・`Parameters`・`ReturnType`・`Awaited`・`typeof` を使う |
| object 引数 | 位置でなく object で渡し、引数の順を自己記述にする。hot path（毎フレームの描画、tokenizer、parser）は除く |
| 本物のテスト | 走らせられるものを mock しない。framework の本物のテストの primitive と leak・disposable の検査を使い、UI は動いている build で確かめる。ローカルで走らせられないものだけ mock |
| 構造化ログ | id から追えるだけの context を持つ構造化 logger を使う。出荷するコードに `console.log` を残さない |
