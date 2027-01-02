# mise の外で固定したバージョン

SKILL.md の各手順から Read する。`$SKILL_DIR` と、判定や表の書き方などの共通の決まりは SKILL.md に従う。

dotfiles には、mise も brew も上げないバージョンがある。`collect.sh` は本体の origin/main から今のバージョンを読み、`pin` の行として出す。

| 名前 | 書いてある場所 | upstream | 書き換えるもの |
|---|---|---|---|
| `pin:gitleaks` | `.github/workflows/gitleaks.yml` | `gitleaks/gitleaks` | `GITLEAKS_VERSION` と `GITLEAKS_SHA256` |
| `pin:nvim` | `install.sh`（Ubuntu の Neovim） | `neovim/neovim` | `NVIM_VERSION`（digest は `install.sh` が実行時に引く） |
| `pin:safe-chain` | `README.md` の safe-chain のインストール手順 | `AikidoSec/safe-chain` | URL と Release のリンクのバージョン、checksum |
| `pin:<o>/<r>` | `.github/workflows/*.yml` の `uses:` | その action の repo | SHA と `# v…` のコメント（同じ action は全部） |

候補は、168 時間以上たった Release のうち同じメジャーの最新。`pin:gitleaks` は `configs/mise/config.toml` の gitleaks と同じバージョンにそろえるので、片方だけが承認されないように表で並べて出す。

## 手順 1: 候補の収集

`collect.sh` が失敗した行は、表の場所から今のバージョンを読み、`bash "${SKILL_DIR:?}/scripts/gh-releases.sh" <o>/<r>` で候補を選ぶ。

## 手順 2: 確認

`check.sh` が advisory（action は `actions` の ecosystem も）と compare を取る。gitleaks・Neovim・safe-chain は asset を落として digest と attestation を見る。action は commit の SHA で固定するので署名は見ない。

- action は、`collect.sh` が記録した `今の SHA` と `候補の SHA` を比べる。どのファイルを実行するかは action ごとに違うので、compare の全文にある全ファイルの patch を読む
- `差し替えの疑い`（asset の `updated_at` が `published_at` より後）か、`uploader` が前の版と違うときは要判断
- `付け替えの疑い`（候補の tag の commit が Release の公開より後）は、止めて報告する

## 手順 4: worktree のファイルを書き換える

承認した分だけ、`$WT` のファイルを Edit で書き換える。本体のファイルは変えない。

- gitleaks: `GITLEAKS_SHA256` は、`check.sh` が出した `gitleaks_<cand>_linux_x64.tar.gz` の sha256。checksums のファイルと一致しなければ書き換えずに止める
- safe-chain: checksum は、`check.sh` が出した `install-safe-chain.sh` の sha256。upstream の README の「Installation」の値と違えば書き換えずに止める。書き換えても入っている safe-chain は上がらないので、報告に README のコマンドを実行する必要があることを書く
- action: 書き込むのは印の `候補の SHA`（確認した commit）。書く前に次で tag を引き直し、違えば書き換えずに止める。`uses:` の行は全部置き換える

```bash
gh api repos/<o>/<r>/commits/<cand の tag> --jq .sha
```
