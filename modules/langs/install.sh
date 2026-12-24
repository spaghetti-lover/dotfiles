#!/usr/bin/env bash
set -euo pipefail

# Omarchy manages its own mise toolchains.
[[ "$(uname -s)" == Darwin ]] || exit 0

mise -C / install

# .zshrc activates mise for interactive shells; other login shells get the shims.
profile="$HOME/.zprofile"
line='command -v mise >/dev/null && eval "$(mise activate zsh --shims)"'
if ! grep -qsF "$line" "$profile"; then
  printf '\n# Toolchains from mise\n%s\n' "$line" >>"$profile"
fi
