#!/usr/bin/env bash

set -uo pipefail

YABAI=/opt/homebrew/bin/yabai
JQ=/opt/homebrew/bin/jq

# app name (as yabai reports it) -> workspace label from setup-spaces.sh
PLACES='{
  "Rex": "ws1",
  "Google Chrome": "ws3",
  "Zalo": "ws4",
  "OpenBot": "ws5",
  "Obsidian": "ws9"
}'

# Opened from here instead of Login Items: when they start before yabai,
# yabai never gets an accessibility handle to their window and cannot move it.
LAUNCH=(Rex Zalo)

LOG="$HOME/.cache/yabai/startup-apps.log"
SECONDS_MAX=120
SETTLED=3 # passes a window must sit on its workspace before we let it go

# Only once per boot: a yabai restart later must not yank windows back.
boot=$(sysctl -n kern.boottime | sed -E 's/^\{ sec = ([0-9]+).*/\1/')
mark="${TMPDIR:-/tmp}/yabai-startup-apps-${boot}"
if [[ ${1:-} != --force ]]; then
  [[ -e $mark ]] && exit 0
  touch "$mark"
fi

mkdir -p "$(dirname "$LOG")"
exec >"$LOG" 2>&1
log() { printf '%s %s\n' "$(date +%T)" "$*"; }
log "start (boot $boot)"

for app in "${LAUNCH[@]}"; do
  pgrep -xq "$app" || open -g -a "$app"
done

# Login items open at their own pace, macOS restores some windows late, and a
# move can report success while the scripting addition is still loading, so
# keep checking until each window has stayed put for a few passes.
seen="" # "id:count" pairs
count_of() {
  local pair
  for pair in $seen; do
    [[ ${pair%%:*} == "$1" ]] && {
      echo "${pair##*:}"
      return
    }
  done
  echo 0
}
set_count() {
  local pair out=""
  for pair in $seen; do
    [[ ${pair%%:*} == "$1" ]] || out+="$pair "
  done
  seen="$out$1:$2"
}

end=$((SECONDS + SECONDS_MAX))
while ((SECONDS < end)); do
  spaces=$("$YABAI" -m query --spaces 2>/dev/null) || {
    sleep 2
    continue
  }
  rows=$("$YABAI" -m query --windows 2>/dev/null | "$JQ" -r \
    --argjson places "$PLACES" --argjson spaces "$spaces" '
      ($spaces | map({key: (.label // ""), value: .index}) | from_entries) as $idx
      | .[]
      | select(."is-minimized" == false)
      | select($places[.app] != null)
      | "\(.id) \(.space) \($places[.app]) \($idx[$places[.app]] // "")\t\(.app)"
    ') || rows=""

  apps_seen=" "
  pending=0
  while IFS=$'\t' read -r fields app; do
    [[ -n $fields ]] || continue
    read -r id space label target <<<"$fields"
    apps_seen+="$app|"
    n=$(count_of "$id")
    ((n >= SETTLED)) && continue
    pending=1
    if [[ -n $target && $space == "$target" ]]; then
      set_count "$id" $((n + 1))
    else
      if out=$("$YABAI" -m window "$id" --space "$label" 2>&1); then
        log "moved $app ($id) from space $space to $label"
      else
        log "failed to move $app ($id) to $label: $out"
      fi
      set_count "$id" 0
    fi
  done <<<"$rows"

  missing=$(printf '%s' "$PLACES" | "$JQ" -r --arg seen "$apps_seen" '
    keys[] | . as $app | select($seen | contains($app + "|") | not)
  ' | paste -sd, -)
  if ((pending == 0)) && [[ -z $missing ]]; then
    log "all placed"
    break
  fi
  sleep 2
done
[[ -n ${missing:-} ]] && log "never saw: $missing"

"$YABAI" -m space --focus ws1 2>/dev/null

# An app that started alongside yabai can sit on the right workspace and still
# have no accessibility handle, so yabai cannot tile it. Only a yabai restart
# picks it up. It comes last because it may kill this script, and the mark stops
# the next run from getting this far again.
stuck=$("$YABAI" -m query --windows 2>/dev/null | "$JQ" -r --argjson places "$PLACES" '
  [.[]
    | select($places[.app] != null and ."is-minimized" == false)
    | select(."has-ax-reference" == false)
    | "\(.app) (\(.id))"] | join(", ")
')
if [[ -n $stuck ]]; then
  log "no accessibility handle: $stuck; restarting yabai"
  touch "$mark"
  "$YABAI" --restart-service
fi

log "done"
exit 0
