#!/usr/bin/env zsh
# Environment variables and PATH exports

typeset -U path PATH

# Editor
export EDITOR=nvim

# pnpm
if [[ "$OSTYPE" == darwin* ]]; then
  export PNPM_HOME="$HOME/Library/pnpm"
else
  export PNPM_HOME="${XDG_DATA_HOME:-$HOME/.local/share}/pnpm"
fi
case ":$PATH:" in
  *":$PNPM_HOME:"*) ;;
  *) export PATH="$PNPM_HOME:$PATH" ;;
esac

# bun
export BUN_INSTALL="$HOME/.bun"
case ":$PATH:" in
  *":$BUN_INSTALL/bin:"*) ;;
  *) export PATH="$BUN_INSTALL/bin:$PATH" ;;
esac

# Go binaries
case ":$PATH:" in
  *":$HOME/go/bin:"*) ;;
  *) export PATH="$PATH:$HOME/go/bin" ;;
esac

# Ahead of /usr/bin so the nvim install.sh links here wins over apt's neovim.
# Set here, not in zprofile: terminals on Ubuntu start non-login shells
path=("$HOME/.local/bin" $path)
