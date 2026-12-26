---
paths:
  - "configs/claude/**"
---

# Claude Code Config Rules

- Don't put `//` comments in the `permissions` arrays — Claude Code v2.1.216+ warns on unknown deny/ask rules (`"// ..." matches no known tool`). File rules must use `Edit()`/`Read()`, not `Write()`/`Glob()` (file permission checks only consult those two forms; `Write()`/`Glob()` are silently ignored)
- Don't add `Bash(git -C * <subcmd> *)`-style **allow** rules — the wildcard before the subcommand also matches injected options (`-c core.fsmonitor=...`, `--exec-path`), so arbitrary commands get approved without a prompt, and Claude Code warns about it at every startup. Cross-repo `git -C` is handled by the auto-mode classifier + PreToolUse validator instead (removed in this repo once; don't reintroduce). Wildcards in `ask` rules are fine — worst case is an extra prompt
- An **allow** match also approves a retry with `dangerouslyDisableSandbox: true` without a prompt or the auto-mode classifier. Don't allow commands that can run arbitrary programs through arguments or repo config (`git commit` hooks, `git fetch --upload-pack`, `rg --pre`, linters with JS/Python config) or write files through arguments (`sort -o`, `git diff --output`, `yq -i`). The hook suite rejects the ones already removed. Commands in `excludedCommands` (`git pull`, `terraform`, `npm`, `docker`, `gh`) run outside the sandbox either way, so this rule doesn't cover them
- Update `setup-claude.sh` when adding new symlink targets
- Use `set -euo pipefail` in hook scripts, except `pretooluse-validate-command.sh` — with `-e` the hook exits with the failing command's status, and under `onFailure: "block"` any non-zero helper (e.g. `grep` with no match) blocks every command
- The PreToolUse validator fails closed: its settings.json entry has `"timeout": 10` and `"onFailure": "block"`, and the script exits 1 when `jq` is missing. A validator that fails open drops every deny silently, and nobody notices the gate is gone. If it blocks every Bash command, fix it with the Edit tool (the hook matches only `Bash`) — drop `onFailure` or repair the path/`jq`
- `herdr-agent-state.sh` は herdr が生成・管理する（`# installed by herdr` ヘッダと `HERDR_INTEGRATION_VERSION` が目印、状態は `herdr integration status`）。この repo の hook 規約は**適用外**で、手で編集しない — `herdr integration install` と herdr 本体の更新が上書きする。`~/.claude/hooks` は repo への symlink なので herdr の書き込みは working tree に直接現れる。統合を更新したら差分をそのままコミットすること（整形やスタイル修正を加えない）