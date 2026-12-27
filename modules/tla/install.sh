#!/usr/bin/env bash
set -euo pipefail

dir="$HOME/.local/share/tla" # nvim's lua/config/tla.lua reads both tools here

if ! mise exec -- java -version &>/dev/null; then
  mise use --global java@temurin-25
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$dir"

verify() { # <file> <sha256>
  [[ "$(sha256sum "$1")" == "$2 "* ]]
}

download() { # <url> <sha256> <file>
  curl -fsSL -o "$3" "$1"
  verify "$3" "$2" || {
    echo "tla: checksum mismatch for $1" >&2
    exit 1
  }
}

# v1.8.0 is rebuilt in place on every upstream commit, so pin the last fixed release.
version=1.7.4
sha256=936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88
jar="$dir/tla2tools.jar"
if [[ -f "$jar" ]] && verify "$jar" "$sha256"; then
  echo "tla: tla2tools $version already installed"
else
  download "https://github.com/tlaplus/tlaplus/releases/download/v$version/tla2tools.jar" "$sha256" "$tmp/tla2tools.jar"
  chmod 644 "$tmp/tla2tools.jar"
  mv "$tmp/tla2tools.jar" "$jar"
  echo "tla: installed tla2tools $version"
fi

# The formatter. Its archives hold a single binary in release/.
version=0.4.1
case "$(uname -sm)" in
  "Darwin arm64")
    archive="tlafmt_v${version}_aarch64-apple-darwin.zip"
    sha256=68bd97da0bee30b6b016cabc0bc508208138696bd1df9ecfc073a6119578adac
    ;;
  "Linux x86_64")
    archive="tlafmt_v${version}_x86_64-unknown-linux-musl.tar.gz"
    sha256=e1ed7bcd1a699f09d4f9c278987f54d216b4cdf5934f995becaeb81a9fbb91be
    ;;
  *)
    echo "tla: no tlafmt build for $(uname -sm), skipping the formatter" >&2
    exit 0
    ;;
esac
if [[ "$("$dir/tlafmt" --version 2>/dev/null)" == *" $version" ]]; then
  echo "tla: tlafmt $version already installed"
  exit 0
fi
download "https://github.com/domodwyer/tlafmt/releases/download/v$version/$archive" "$sha256" "$tmp/$archive"
mkdir "$tmp/tlafmt"
case "$archive" in
  *.zip) unzip -q "$tmp/$archive" -d "$tmp/tlafmt" ;;
  *) tar -xzf "$tmp/$archive" -C "$tmp/tlafmt" ;;
esac
install -m 755 "$tmp/tlafmt/release/"tlafmt_* "$dir/tlafmt"
echo "tla: installed tlafmt $version"
