#!/usr/bin/env bash

set -uo pipefail

YABAI=/opt/homebrew/bin/yabai
MARK="$HOME/.cache/yabai/no-sa"
SOCKET="/tmp/yabai-sa_${USER:-$(id -un)}.socket"

# Dock is often not up yet at login, so --retry keeps trying for a while.
tries=1
[[ ${1:-} == --retry ]] && tries=15

# `yabai --load-sa` also exits non-zero when the addition is already loaded,
# so ask the payload inside Dock instead of trusting the exit status.
sa_alive() { /usr/bin/nc -U -w 1 "$SOCKET" </dev/null >/dev/null 2>&1; }

for ((i = 0; i < tries; i++)); do
  sudo -n "$YABAI" --load-sa 2>/dev/null
  if sa_alive; then
    rm -f "$MARK"
    # The focus hack fights the scripting addition; never leave both on.
    "$YABAI" -m config skip_window_focus_animation off
    exit 0
  fi
  ((i + 1 < tries)) && sleep 2
done

mkdir -p "$(dirname "$MARK")" && touch "$MARK"
"$YABAI" -m config skip_window_focus_animation on
exit 1
