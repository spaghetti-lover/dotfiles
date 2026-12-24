#!/usr/bin/env bash
set -euo pipefail

mode="${1:---install}"
case "$mode" in
  --install | --check | --print) ;;
  *)
    echo "Usage: $0 [--install|--check|--print] [module...]" >&2
    exit 2
    ;;
esac
shift $(($# ? 1 : 0))

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
select_modules "$@"

# Build one Brewfile from every module; taps go first so their formulae resolve.
brewfile() {
  local kind module name
  for kind in tap brew cask go cargo; do
    [[ "$kind" == cask && "$platform" != macos ]] && continue
    for module in "${modules[@]}"; do
      while IFS= read -r name; do
        printf '%s "%s"\n' "$kind" "$name"
      done < <(module_entries "$module" "$kind")
    done
  done | awk '!seen[$0]++'
}

if [[ "$mode" == --print ]]; then
  brewfile
  exit 0
fi

command -v brew >/dev/null || {
  echo "Install Homebrew first: https://brew.sh" >&2
  exit 1
}

file="$(mktemp -t dotfiles-brewfile.XXXXXX)"
trap 'rm -f "$file" "$file.brew"' EXIT
brewfile >"$file"
if [[ "$mode" == --check ]]; then
  brew bundle check --verbose --file="$file"
else
  # On macOS mise provides Go, and brew would install its own for the `go` entries.
  if [[ "$platform" == macos ]] && grep -q '^go ' "$file"; then
    grep -v '^go ' "$file" >"$file.brew"
    brew bundle install --file="$file.brew"
    export MISE_GLOBAL_CONFIG_FILE="$repo/modules/langs/.config/mise/config.toml"
    mise -C / install go
    PATH="$(mise -C / where go)/bin:$PATH"
  fi
  brew bundle install --file="$file"
fi
