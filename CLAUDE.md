# CLAUDE.md

## Overview

Personal dotfiles for macOS/Ubuntu, shared between personal Mac and work Mac.

Three layers — do not mix:
- `configs/` — App configs (XDG-oriented)
- `shell/` — Shared shell config (zsh modules)
- `platform/` — OS-specific overrides (macos/, ubuntu/)

## Key Rules

- **Local files are sacred**: Never commit `shell/zsh/local.zsh`, `.claude/settings.local.json`
- **Verify symlinks** before marking work complete: `find -L ~ -maxdepth 1 -type l; find -L ~/.config ~/.claude -type l`. Expected output is *empty* — `-L` follows targets, so anything printed is a broken link
  - Search `~/.config` at full depth: `install.sh` links `.config/{git,herdr,alacritty,ghostty,mise,zed}/**`, not just its top level

## Commands

```bash
./install.sh                              # Setup (idempotent, creates symlinks)
source ~/.zshrc                           # Reload shell (not from agent Bash)
zsh -i -c exit                            # Check zsh startup for errors (agent-safe)
herdr server reload-config                # Reload herdr config.toml in the running server
./configs/claude/setup-claude.sh          # Setup Claude Code symlinks

bash configs/claude/hooks/test-pretooluse-validate-command.sh          # Hook validator tests
bash configs/claude/hooks/test-pretooluse-pr-body.sh                   # PR body review hook tests
bash configs/claude/hooks/test-pretooluse-added-comments.sh            # Added comments review hook tests
bash configs/claude/hooks/test-session-end-usage.sh                   # SessionEnd usage hook tests
bash configs/claude/hooks/test-worktree-git-wt.sh                      # Worktree hook tests
HOOK_BASH=/bin/bash bash configs/claude/hooks/test-pretooluse-validate-command.sh   # Same, under macOS bash 3.2
```

CI runs on every same-repo PR (fork PRs are skipped by design):
- `.github/workflows/hooks-test.yml` — the hook suites on bash 5 and on bash 3.2 (a `bash:3.2` container on ubuntu), plus a macOS job for BSD userland and Apple's `/bin/bash` that is not meant to be a required check (macOS runners are sometimes never allocated)
- `.github/workflows/scripts-check.yml` — runs `install.sh` into an empty `HOME` through `.github/scripts/check-install.sh` (on ubuntu: the Ubuntu branch, plus the macOS branch with a fake `uname`; the macOS branch also on a macOS runner, not meant to be a required check), and checks the skill scripts (`shellcheck -S error`, `py_compile`, `node --check`, their `tests/` and `*.test.cjs`), plus `.github/scripts/check-hook-python.sh` (hooks start Python only as `python3 -I`, and the `herdr-agent-state.sh` command in `settings.json` starts with `cd / && PYTHONPATH= `) and its test `test-check-hook-python.sh`

Neither workflow has a `paths` filter: a required status check that never reports blocks the merge.

## Non-Obvious Patterns

- `shell/zshrc` is a thin loader — add shell config to numbered modules in `shell/zsh/`, not to zshrc directly (naming + local-file rules in `.claude/rules/shell-config.md`)
- `configs/alacritty/alacritty.toml` imports the shared modules `theme`/`font`/`font-size`/`shared`. `pane.toml` is **not** one of them — its only importer is `btop.toml`, which `install.sh` never links. `platform/ubuntu/alacritty.toml` has no `import` at all, so a change to a shared module does not reach Ubuntu
- `configs/nvim/` is the LazyVim config. `lazy-lock.json` is committed on purpose to pin plugins against supply-chain attacks; update plugins with the `update-nvim-plugins` skill, never `:Lazy update`/`sync` (README's "Neovim Plugin Updates")
- `configs/vscode/settings.json` (VS Code) and `configs/cursor/settings.json` (Cursor) are copies that differ only in the `extensions.autoUpdate` line (value and comment): VS Code migrates `false` to `"off"` on startup, while Cursor reads `"off"` as on. When you edit one, apply the same change to the other and check with `bash configs/vscode/check-settings-sync.sh`, which CI (`.github/workflows/editor-settings.yml`) also runs
- `configs/vim/` is legacy (vim-plug era) — do not modify
- `configs/herdr/config.toml` keeps herdr's default `ctrl+b` prefix by omitting `[keys]` entirely. Validate edits with `herdr config check`; the full key list is `herdr --default-config`
- `configs/claude/CLAUDE.md` is symlinked to `~/.claude/CLAUDE.md` (global rules for all projects) — separate scope from this repo's `./CLAUDE.md`, not duplication
- Claude Code config conventions live in `.claude/rules/claude-config.md` (path-scoped to `configs/claude/**`); the PreToolUse validator's stripping algorithm and bypass history live in `.claude/rules/pretooluse-validator.md` (path-scoped to `configs/claude/hooks/**`, `configs/claude/settings.json`, and `.github/workflows/hooks-test.yml`)
