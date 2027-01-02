# Homebrew の formula・cask

SKILL.md の各手順から Read する。`$SKILL_DIR` と、判定や表の書き方などの共通の決まりは SKILL.md に従う。

## developer command を使わない

`brew cat`、`brew verify`、`brew unpack`、`brew livecheck`、`brew edit` などの developer command（`$(brew --repository)/Library/Homebrew/dev-cmd/` にあるもの）は使わない。1 回実行すると developer mode が on になって残り、`brew update` が Homebrew を release の tag に固定しなくなる。formula と cask の中身は `gh api` で tap の repo から読む。

`brew developer` が enabled と出たら、表の下にそのことを書く。off にする（`brew developer off`）かは承認を取る。

## 手順 1: 候補の収集

最初に `brew update` でメタデータをそろえる（ツールは更新しない）。以降は `HOMEBREW_NO_AUTO_UPDATE=1` を付け、確認した版と実際に入る版がずれないようにする。

```bash
brew update
HOMEBREW_NO_AUTO_UPDATE=1 brew outdated --json=v2 > "$TMPDIR/brew-outdated.json"
brew info --json=v2 --installed | jq -r '.formulae[] | select(any(.installed[]; .installed_on_request)) | .full_name' > "$TMPDIR/brew-onreq.txt"
jq -r '.formulae[].name' "$TMPDIR/brew-outdated.json" | grep -xFf "$TMPDIR/brew-onreq.txt"    # 自分で入れた formula
jq -r '.casks[] | "\(.name) \(.installed_versions|join(",")) -> \(.current_version)"' "$TMPDIR/brew-outdated.json"
HOMEBREW_NO_AUTO_UPDATE=1 brew outdated --vulnerable <自分で入れた outdated formula ...>    # 現行版に既知の脆弱性があるもの
```

- formula・cask の名前を変数で渡すときは、SKILL.md の「Execution Process」の zsh の単語分割の注意に従う
- `--vulnerable` は名前を付けずに呼ぶと、走査できない formula が 1 つでもあると `Error: Incomplete vulnerability scan for: ...` で止まる。候補の名前を渡す。候補自体が走査できなければ表の advisory 列に「OSV 走査不可」と書く
- `brew list --installed-on-request` は tap の formula を短い名前（`supabase`）で返し、`brew outdated` は完全名（`supabase/tap/supabase`）で返すので突き合わせに使わない。上の `brew info --json=v2` の `full_name` で突き合わせる
- 巻き込まれる依存は dry-run で洗い出す。対象に挙げていないパッケージが出たら、それが巻き込み依存。`Would upgrade N dependencies` は上がる依存、`Would install N dependencies` は新しく入る依存、`Would upgrade N dependents` は対象に依存していて一緒に上がる formula で、どれも表に出して手順 2 で確かめる
- `brew-collect.sh` は、dry-run が失敗したとき、知らない `==>` の見出しがあるとき、見出しの件数だけ依存を読めないときは exit 1 で止まる。Homebrew の出力が変わっていたら、dotfiles の worktree で script を直す
- upstream が GitHub に無い formula の advisory は `brew vulns --json <名前 ...>` で引く。`skipped_formulae` に入ったものは OSV でも調べられない

```bash
HOMEBREW_NO_AUTO_UPDATE=1 brew upgrade --dry-run --formula <自分で入れた outdated formula ...>
```

## 手順 2-1: tap の commit 日

```bash
gh api 'repos/Homebrew/homebrew-core/commits?path=Formula/p/pipx.rb&per_page=1' --jq '.[0] | "\(.commit.committer.date) \(.commit.message|split("\n")[0])"'
```

## 手順 2: homebrew/core の formula

168 時間未満でも手順 2-2〜2-4 を行い、判定は SKILL.md の表に従う。第三者 tap の formula と cask も同じ確認をするが、差分はいつも確認不可で、判定は要判断（見送りの条件を満たせば見送り）になる。

## 手順 2-4: upstream の repo

`collect.sh` は formula の url と homepage から GitHub の repo を取り、PyPI の sdist なら PyPI の `project_urls` も見る。それでも repo が空の候補は、次の順で探す。

1. `brew info --json=v2 <name>` の `.homepage` のページと、upstream の公式ドキュメントでソースの repo を確かめる
2. 見つかったら tag を確かめて `bash ~/.claude/skills/update-local-tools/scripts/check.sh --tags <o>/<r> <今の tag> <候補の tag> <名前>` で取り直す
3. 公式の場所から GitHub の repo にたどれないときは「コード確認不可」と書く。名前が似ているだけの repo は使わない

## 手順 2-4: cask と第三者 tap の formula

`check.sh` が出す `tap=`・`ファイル=`・`url=` を使い、`brew update` 後の手元の tap を読んで、承認を求めるときの材料にする。`check.sh` の upstream の compare も材料で、配る物がその repo のソースから作られたことは示さない。

```bash
# 手元に入っている formula と、tap の今の formula の差分（formula だけ）
diff "$(brew --prefix <名前>)/.brew/<名前の末尾>.rb" "$(brew --repository <tap>)/<ファイル>"
# tap のファイルの履歴
git -C "$(brew --repository <tap>)" log -p -10 -- <ファイル>
```

手元に tap の clone が無い（homebrew/cask を API で使っている）ときは `https://github.com/Homebrew/homebrew-cask/commits/HEAD/<ファイル>` を読む。

## 手順 2-4: revision だけの更新と新しく入る依存

- homebrew/core の revision だけの更新（`2.1.1` → `2.1.1_1`）は upstream のコードが同じなので、tap の formula の差分だけを見る。`check.sh` は、入っているバージョンか revision を入れた commit（revision 0 なら `url` を今のバージョンに変えた commit、N なら `revision N` を足した commit）までの patch を `check.md` に出す。その commit の時点の `.rb` のバージョンと revision が今のものと違えば先に進み、10 件で着かなければ「コード確認不可」
- 新しく入る依存は比べる版が無いので、advisory、報道、署名と tap の formula の直近の commit を見て「コード確認不可」と書く
