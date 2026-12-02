#!/bin/bash
#
# Guided RSSI calibration walk. The Mac speaks each position; stay there
# (still, normal posture) until the next cue. Logs Mac-side RSSI of the
# watch (~1 sample/s) plus phase markers, for rssi-analyze.py.
#
#   ./rssi-walk.sh [seconds-per-position] [outdir]
#
set -euo pipefail
cd "$(dirname "$0")"
PER="${1:-20}"
OUT="${2:-rssi-runs/$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$OUT"
AGENT=Agent/build/WatchUnlockAgent.app/Contents/MacOS/WatchUnlockAgent

POSITIONS=(
  "typing|Hands on the keyboard, typing position."
  "lap|Sit back, hands in your lap."
  "arm-away|Still seated, let the watch arm hang down on the far side of your body."
  "1m-facing|Stand one meter from the Mac, facing it."
  "1m-back|Stay at one meter, turn your back to the Mac."
  "2m|Move to two meters, facing the Mac."
  "3m|Move to three or four meters."
  "next-room|Go to the next room, or as far as you can, behind a wall if possible."
  "return|Come back and sit at the Mac, hands on the keyboard."
)

total=$(( ${#POSITIONS[@]} * (PER + 6) + 10 ))
"$AGENT" --rssi-probe "$total" > "$OUT/samples.tsv" 2> "$OUT/probe.err" &
PROBE=$!
trap 'kill $PROBE 2>/dev/null || true' EXIT
sleep 3

say "R S S I walk. ${#POSITIONS[@]} positions, $PER seconds each. Listen for each cue."
for p in "${POSITIONS[@]}"; do
  name="${p%%|*}"; text="${p#*|}"
  say "$text"
  sleep 4                                   # time to get there
  echo -e "$(python3 -c 'import time;print(int(time.time()*1000))')\tstart\t$name" >> "$OUT/markers.tsv"
  echo "[$name] $text"
  sleep "$PER"
  echo -e "$(python3 -c 'import time;print(int(time.time()*1000))')\tend\t$name" >> "$OUT/markers.tsv"
  afplay /System/Library/Sounds/Tink.aiff || true
done
say "Done. Thank you."
kill $PROBE 2>/dev/null || true
echo "saved: $OUT"
