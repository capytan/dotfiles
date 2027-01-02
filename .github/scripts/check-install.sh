#!/bin/bash
# usage: check-install.sh <macos|ubuntu>
# The argument only selects the checks: install.sh picks its branch from `uname -s`.
set -euo pipefail

branch="${1:?usage: check-install.sh <macos|ubuntu>}"
repo="$(cd "$(dirname "$0")/../.." && pwd)"
HOME="$(mktemp -d "${TMPDIR:-/tmp}/install-home.XXXXXX")"
export HOME

fail() {
  echo "check-install: $1" >&2
  exit 1
}

expect_link() {
  [[ -L "$1" && "$(readlink "$1")" == "$2" ]] || fail "not linked: $1 -> $2"
}

case "$branch" in
  macos)
    alacritty="$repo/configs/alacritty/alacritty.toml"
    ;;
  ubuntu)
    alacritty="$repo/platform/ubuntu/alacritty.toml"
    # A stand-in for the pinned Neovim keeps install.sh from downloading it: the GitHub API
    # rate limit on shared runners would make a required check flaky
    version="$(sed -n 's/^ *NVIM_VERSION="\(.*\)"$/\1/p' "$repo/install.sh")"
    [[ -n "$version" ]] || fail "NVIM_VERSION not found in install.sh"
    nvim="$HOME/.local/opt/nvim-$version/bin/nvim"
    mkdir -p "$(dirname "$nvim")"
    printf '#!/bin/sh\n' >"$nvim"
    chmod +x "$nvim"
    ;;
  *) fail "unknown branch: $branch" ;;
esac

"$repo/install.sh"
# It must be re-runnable
"$repo/install.sh"

expect_link "$HOME/.config/alacritty/alacritty.toml" "$alacritty"
# install.sh silently skips setup-claude.sh when it is not executable
expect_link "$HOME/.claude/hooks" "$repo/configs/claude/hooks"
expect_link "$HOME/.claude/settings.json" "$repo/configs/claude/settings.json"

case "$branch" in
  macos)
    support="$HOME/Library/Application Support"
    expect_link "$support/Cursor/User/settings.json" "$repo/configs/cursor/settings.json"
    expect_link "$support/Code/User/settings.json" "$repo/configs/vscode/settings.json"
    for policy in sandbox.json permissions.json; do
      [[ ! -L "$HOME/.cursor/$policy" ]] && cmp -s "$repo/configs/cursor/$policy" "$HOME/.cursor/$policy" ||
        fail "not copied: $HOME/.cursor/$policy"
    done
    ;;
  ubuntu)
    expect_link "$HOME/.local/bin/nvim" "$nvim"
    ;;
esac

# install.sh compares link targets as strings only, so a missing target passes its own report
broken="$(find -L "$HOME" -type l)"
[[ -z "$broken" ]] || fail "broken symlinks: $broken"

echo "check-install: $branch ok"
