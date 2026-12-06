# IaC の変種（Terraform・CDK のリポジトリ）

IaC では環境が常に動いているので Launch は無い。Drive は「plan・diff を読む」と「AWS の実物を読み取りで見る」に分かれる。feature map は stack（または module）ごとに 1 ファイル。書き込み（`apply`、`deploy`、`update-*`、`put-*`）は生成物の手順に入れず、オーナーの手と書く。

## 生成物の節

```markdown
---
name: verify-<repo>
description: <repo> の Terraform（または CDK）の変更を、plan・diff と AWS の実物の読み取りで確かめる手順。PR の前後、deploy の後、インシデントの切り分けで「本当にそうなっているか」を見るときに使う。stack ごとの手順は features/ にある。
---

# verify-<repo>

## Doctor（最初に 1 回。読み取りだけ）

`aws sts get-caller-identity` のアカウント ID が想定の環境（dev / prod）と一致すること、`terraform workspace show`（CDK なら対象の context）が対象の環境であること、state の lock が無いこと。違えば止まる。

## Plan（読み取り）

- Terraform: 対象のディレクトリで `terraform plan -lock=false -out=<作業ディレクトリ>/plan.bin`。`-target` で絞らない。`terraform show -json plan.bin` を `jq` で読み、`replace` と `delete` を先に数える
- CDK: `npx cdk diff <stack> --no-color --no-change-set`。既定の `cdk diff` は CloudFormation の change set を作る（書き込み）ので外す。`[-]` の削除と `may be replaced`・`requires replacement` を先に数える
- 差分が無いことを確かめる仕事（refactor、依存の bump）では、`No changes` の出力をそのまま証拠にする

## Drive（実物を見る。読み取り）

stack ごとの `features/<stack>.md` の確かめ方のコマンドを打つ。全部読み取り（`describe-*`、`get-*`、`list-*`、`dig`、`curl -sI`、`openssl s_client`）。

## Evidence

- コマンドと出力をそのまま作業ディレクトリの `evidence/` に置き、報告から指す
- 前後を比べる仕事では、変更の前の値を先に取る。取り忘れると比べられない
- 副作用（ログが出た、メトリクスが動いた、通知が来た）も見る
- dry-run や Count モードは名前を信じず、何を飛ばすかを観察で確かめる（WAF の Count は Block しないが、ログには出る）

## Cleanup

読み取りだけなので消すものは無い。plan のファイルと evidence は残す。

## 保守

stack を足した・消した PR では `features/` も同じ PR で直す。定期の見直しは `create-verification-skill` の「保守の pass」を走らせ、結果は `clean` / `changed` / `blocked` のどれか 1 つ。
```

## features/<stack>.md の例（ALB の TLS）

```markdown
# <env> の ALB と TLS

利用者は `https://<domain>` に TLS 1.2 以上で接続でき、HTTP は HTTPS に redirect される。

## Sub-features

- `alb-tls-policy` 443 の listener の SSL policy が想定のもの
- `alb-redirect` 80 番は 443 番への 301
- `alb-cert` 証明書が ACM で有効で、期限が 30 日以上先

## How to get to it (user POV)

- ブラウザで `https://<domain>`
- `curl -sI http://<domain>` で redirect を見る

## Driving it with aws CLI

Preconditions:

- Doctor が通っている
- `dig +short <domain>` が ALB を指している

- listener の policy。`aws elbv2 describe-listeners --load-balancer-arn <arn> --query 'Listeners[?Port==`443`].SslPolicy'`。期待: policy の名前が 1 つ
- redirect。`curl -sI http://<domain>`。期待: `301` と `Location: https://`
- policy が許す protocol。`aws elbv2 describe-ssl-policies --names <policy> --query 'SslPolicies[0].SslProtocols'`。期待: `TLSv1.2` 以上だけ。OpenSSL 3 の client は既定で TLS 1.1 を送らないので、`openssl s_client -tls1_1` の失敗は server が拒否した証拠にならない
- handshake。`openssl s_client -connect <domain>:443 -servername <domain> -tls1_2 </dev/null`。期待: 成功
- 証明書。`aws acm describe-certificate --certificate-arn <arn> --query 'Certificate.NotAfter'`。期待: 30 日以上先

## Gotchas

- CloudFront を前に置いている環境では、CloudFront の security policy も見る
- `openssl s_client` はバージョンによって SNI を自動で送らない。`-servername` を付ける
- Route53 の TTL が残っている間は `dig` が古い値を返す
```
