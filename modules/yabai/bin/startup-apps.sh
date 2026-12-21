#!/usr/bin/env bash

set -uo pipefail

YABAI=/opt/homebrew/bin/yabai
JQ=/opt/homebrew/bin/jq

# app name (as yabai reports it) -> workspace label from setup-spaces.sh
PLACES=(
  "Rex:ws1"
  "Google Chrome:ws3"
  "Zalo:ws4"
  "OpenBot:ws5"
  "Obsidian:ws9"
)

# Only once per boot: a yabai restart later must not yank windows back.
boot=$(sysctl -n kern.boottime | sed -E 's/.*sec = ([0-9]+).*/\1/')
mark="${TMPDIR:-/tmp}/yabai-startup-apps-${boot}"
[[ -e $mark ]] && exit 0
touch "$mark"

# Login items open at their own pace, and moving windows across spaces needs
# the scripting addition, which reload-sa.sh may still be loading.
pending=("${PLACES[@]}")
for ((t = 0; t < 60 && ${#pending[@]} > 0; t++)); do
  left=()
  for place in "${pending[@]}"; do
    app=${place%:*}
    label=${place##*:}
    ids=$("$YABAI" -m query --windows 2>/dev/null | "$JQ" -r --arg app "$app" '
      .[] | select(.app == $app and ."is-minimized" == false) | .id
    ')
    if [[ -z $ids ]]; then
      left+=("$place")
      continue
    fi
    target=$("$YABAI" -m query --spaces --space "$label" 2>/dev/null | "$JQ" -r '.index // empty')
    placed=true
    for id in $ids; do
      space=$("$YABAI" -m query --windows --window "$id" 2>/dev/null | "$JQ" -r '.space // empty')
      [[ -n $target && $space == "$target" ]] && continue
      "$YABAI" -m window "$id" --space "$label" 2>/dev/null || placed=false
    done
    [[ $placed == true ]] || left+=("$place")
  done
  pending=("${left[@]+"${left[@]}"}")
  ((${#pending[@]} > 0)) && sleep 2
done

"$YABAI" -m space --focus ws1 2>/dev/null
exit 0
