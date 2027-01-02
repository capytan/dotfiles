#!/usr/bin/env zsh
# Ubuntu-specific interactive shell settings

# dircolors
eval "$(dircolors -b)"

# Prompt (Ubuntu uses simple prompt, no starship)
autoload -Uz promptinit
promptinit
prompt adam1
