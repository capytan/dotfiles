# gh の拡張（gh extension）

SKILL.md の各手順から Read する。`$SKILL_DIR` と、判定や表の書き方などの共通の決まりは SKILL.md に従う。

gh の拡張は `~/.local/share/gh/extensions/gh-<name>/` に入る。種類は 3 つあり、扱いが違う（`gh help extension install`、gh の source の `pkg/cmd/extension/manager.go`）。

| 種類 | 見分け方 | 入る物 | `--pin` に渡すもの |
|---|---|---|---|
| precompiled | ディレクトリに `manifest.yml` がある（`tag`・`ispinned` を持つ） | Release の asset のうち、名前が `darwin-arm64` などの platform で終わるバイナリ。darwin-arm64 が無ければ darwin-amd64 に落ちる | Release の tag |
| script | ディレクトリが git の clone（`.git` がある） | repo の default branch の clone | commit の sha（tag も解決される） |
| local | ディレクトリが symlink | `gh extension install .` で入れた開発中のもの | 対象外（表に載せない） |

gh は install のたびに、最新の Release に platform の asset があるかで precompiled か script かを決める。script だった拡張が Release を出し始めると、次の upgrade で precompiled に移る。

## 手順 1: 候補の収集

```bash
gh extension list
find ~/.local/share/gh/extensions -mindepth 1 -maxdepth 1 -name 'gh-*' | while read -r d; do
  if [ -L "$d" ]; then echo "$d local"
  elif [ -f "$d/manifest.yml" ]; then echo "$d precompiled $(grep -E '^(tag|ispinned):' "$d/manifest.yml" | tr '\n' ' ')"
  elif [ -d "$d/.git" ]; then echo "$d script $(git -C "$d" rev-parse HEAD) $(git -C "$d" symbolic-ref --short refs/remotes/origin/HEAD) $(ls -a "$d" | grep '^\.pin-' || true)"
  else echo "$d unknown"; fi
done
```

- `unknown`（install が途中で失敗した残りなど）は候補にせず、報告に書く
- platform（以下 `<plat>`）は macOS の Apple silicon なら `darwin-arm64`、Ubuntu なら `linux-amd64`。gh は名前が `<plat>` で終わる asset を選ぶ（`gh-dash_v4.7.0_darwin-arm64` のような名前もある）
- どの種類も `bash "${SKILL_DIR:?}/scripts/gh-releases.sh" <o>/<r> <plat>` で Release を見る。3 列目が `<plat>` で終わる asset の名前
- precompiled: 168 時間以上たち、3 列目が空でない最新の tag を候補にする。30 件の中に無ければ報告して止める。`<plat>` が `darwin-arm64` で 3 列目が空の Release は、gh が darwin-amd64 の asset に落ちて入れるので、`gh-releases.sh <o>/<r> darwin-amd64` でも見る。そちらで選んだ候補は印 `Rosetta` を付け、手順 2-3 の `<plat>` を `darwin-amd64` にする
- script: zeno.zsh と同じく、`bash "${SKILL_DIR:?}/scripts/activity-tip.sh" <o>/<r> <default branch> "$cutoff"` で 168 時間前の default branch の先頭を候補にする（`cutoff` の作り方は `zeno.md`。default branch は上のループの 4 列目から `origin/` を外したもの）
- script の候補は、`gh api repos/<o>/<r>/compare/<今の HEAD>...<cand> --jq .status` で今の版との前後を見る（読み取りの手順で拡張のディレクトリに fetch しないよう、zeno.md の `merge-base` ではなく API を使う）。`ahead` なら候補あり、`identical` なら候補なし、`behind` なら印 `基準が 168 時間未満`（zeno.zsh と同じ扱い）、`diverged` なら force push なので止めて報告する
- script の拡張でも、最新の Release の 3 列目が空でなければ、gh は install で precompiled として扱い、`--pin <sha>` は Release の tag として探されて失敗する。その拡張は印 `種類が変わる` を付けて要判断にし、precompiled として候補を取り直す
- `gh extension upgrade` は使わない。precompiled は最新の Release を、script は default branch の先頭（`--force` なら `reset --hard origin/HEAD`）を入れるので、7 日ルールを通らない版が入る
- `ispinned: true` や `.pin-<sha>` は、前回このスキルで固定した印。`gh extension upgrade`（`--all` も）は固定した拡張を `pinned extensions can not be upgraded` と出して飛ばす。ただし `--force` を付けると固定を無視して最新に上げる

## 手順 2-2: advisory

SKILL.md の 2-2 の `security-advisories` を拡張の repo に向ける。Go で書かれた拡張は `gh api 'advisories?ecosystem=go&affects=github.com/<o>/<r>&per_page=10'` も見る。

## 手順 2-3: 署名・checksum

`gh help extension` のとおり、拡張は GitHub が検証も署名もしない。precompiled は Release の asset を自分で確かめる。

```bash
gh api repos/<o>/<r>/releases/tags/<tag> --jq '"author=\(.author.login) immutable=\(.immutable) published=\(.published_at)", (.assets[] | "\(.name) \(.digest) \(.uploader.login) \(.updated_at)")'
d=$(mktemp -d)
gh release download <tag> -R <o>/<r> -p '*<plat>' -p '*checksums*' -D "$d"
ls "$d"
(cd "$d" && shasum -a 256 <asset の名前> && grep -F '<asset の名前>' ./*checksums*)
gh attestation verify "$d/<asset の名前>" --repo <o>/<r>
rm "$d"/*; rmdir "$d"
```

- `gh attestation verify` が通れば「attestation あり」。404 なら「署名なし（checksum 一致）」と書き、asset の sha256 が checksums のファイルと API の `digest` に合うかを見る。checksums も `digest` も同じ Release の物なので、壊れていないことは分かるが、Release ごと差し替えられたら分からない。差し替えは次の項で見る
- `digest` が `null`（GitHub が asset の digest を出す前の Release）なら checksums のファイルだけで照合し、checksums のファイルも無ければ「署名なし（checksum なし）」と書き、印 `checksum なし` を付けて要判断にする
- asset の `updated_at` が `published_at` より後（公開のあとに差し替えた）か、`uploader` が前の版の Release と違う（普段は `github-actions[bot]` など）なら、印 `差し替え` を付けて要判断にする。`immutable` が false の Release は公開のあとも asset を差し替えられる
- arm64 の macOS では、gh が落としたバイナリに ad-hoc の署名をかけ直す（`codesign --sign - --force`）ので、入っているファイルの sha256 は asset の `digest` と合わない。照合は落とした asset で行い、入っているファイルでは行わない

## 手順 2-4: コード確認

precompiled も script も `bash "${SKILL_DIR:?}/scripts/compare-risky.sh" <o>/<r> <cur> <cand>` で見る（`cur`・`cand` は tag か commit の sha）。SKILL.md の 2-4 の見る箇所に加えて、次を読む。

- precompiled: `.goreleaser.yml` は `builds` の `ldflags`・`hooks` と `release` の設定を、`go.mod` は依存の追加を読む。差分で見えるのはソースで、asset がそのソースから作られたかは attestation が無ければ確かめられない
- script: 拡張と同じ名前の実行ファイル（`gh-<name>`）と、そこから呼ぶ script の差分を全部読む。gh はこのファイルをそのまま実行する

## 手順 4: 固定した版を入れる

既に入っている拡張に `gh extension install <o>/<r> --pin <tag> --force` を打つと、gh は `--pin` を無視して upgrade に回し、最新を入れる（`pkg/cmd/extension/command.go`）。だから今の拡張のディレクトリを外に移してから、固定して入れる。消さずに移すのは、install が失敗したときに元の版をそのまま戻せるようにするため（入れ直しは、種類が変わった拡張だと同じ理由で失敗する）。

```bash
ext_dir=~/.local/share/gh/extensions/gh-<name>
prev=$(mktemp -d)
echo "$prev"
mv "$ext_dir" "$prev/" && gh extension install <o>/<r> --pin <tag か sha>
```

- 入れたあと、precompiled は `manifest.yml` の `tag` が候補の tag で `ispinned: true`、script は `git -C "$ext_dir" rev-parse HEAD` が候補の sha で `.pin-<sha>` があることを確かめる。通ったら、出した `prev` を `rm -r <prev>` で消す。退避先は試すたびに `mktemp -d` で新しく作り、前の失敗の残りと混ぜない
- `mv` が失敗したら install は走らない。エラーを伝えて止める
- `install` が失敗したら、エラーを原文のまま伝え、`ext_dir` に何か残っていれば手を付けずに報告して止める。何も無ければ `mv <prev>/gh-<name> ~/.local/share/gh/extensions/` で戻し、`gh extension list` に元の版が出ることを確かめてから止める
