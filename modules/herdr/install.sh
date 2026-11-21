#!/usr/bin/env bash
set -euo pipefail

# The herdr-app cask is macOS-only; Linux uses the upstream installer.
if [[ "$(uname -s)" == Linux ]] && ! command -v herdr-app >/dev/null && [[ ! -x "$HOME/.local/bin/herdr-app" ]]; then
  curl -fsSL https://releases.herdr.dev/app/install.sh | sh
fi

command -v herdr >/dev/null || exit 0
plugin_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/agent-numbers" && pwd -P)"
herdr plugin link "$plugin_dir"
