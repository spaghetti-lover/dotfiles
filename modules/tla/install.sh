#!/usr/bin/env bash
set -euo pipefail

# v1.8.0 is rebuilt in place on every upstream commit, so pin the last fixed release.
version=1.7.4
sha256=936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88
jar="$HOME/.local/share/tla/tla2tools.jar" # nvim's lua/config/tla.lua reads it here

if [[ "$(uname -s)" == Linux ]] && ! command -v java >/dev/null; then
  mise use --global java@temurin-25
fi

verify() {
  [[ "$(sha256sum "$1")" == "$sha256 "* ]]
}

if [[ -f "$jar" ]] && verify "$jar"; then
  echo "tla: tla2tools $version already installed"
  exit 0
fi

mkdir -p "$(dirname "$jar")"
tmp="$(mktemp "$jar.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
curl -fsSL -o "$tmp" "https://github.com/tlaplus/tlaplus/releases/download/v$version/tla2tools.jar"
verify "$tmp" || {
  echo "tla: checksum mismatch for tla2tools $version" >&2
  exit 1
}
chmod 644 "$tmp"
mv "$tmp" "$jar"
echo "tla: installed tla2tools $version"
