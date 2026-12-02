#!/bin/bash
#
# measure-ble.sh — R3 sleep tests. RUN THIS YOURSELF (the agent must not sleep
# the Mac). It measures:
#   1. baseline: cold discovery + connect + first sign, then steady-state n=50
#   2. after DISPLAY sleep  (pmset displaysleepnow)
#   3. after SYSTEM sleep   (pmset sleepnow)
#
# Preconditions:
#   - The watch app's foreground service is running (screen can be off).
#   - Bluetooth is on.
#
# Usage: ./measure-ble.sh [--rounds N] [--skip-baseline]
#
set -euo pipefail
cd "$(dirname "$0")"

ROUNDS=50
SKIP_BASELINE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --rounds) ROUNDS="$2"; shift 2 ;;
    --skip-baseline) SKIP_BASELINE=1; shift ;;
    *) echo "unknown arg: $1"; exit 2 ;;
  esac
done

PROBE="./BleProbe/build/BleProbe"
[[ -x "$PROBE" ]] || { echo "Build BleProbe first: (cd BleProbe && ./build.sh)"; exit 1; }

hr() { printf '%s\n' "------------------------------------------------------------"; }

if [[ "$SKIP_BASELINE" == 0 ]]; then
  hr; echo "1. BASELINE (steady state)"; hr
  "$PROBE" --rounds "$ROUNDS"
fi

hr; echo "2. DISPLAY SLEEP"; hr
echo "The Mac's display will sleep in 3 s. After it goes dark, wait ~5 s,"
echo "then press a key / move the mouse to wake it. This script continues"
echo "running while the display is off."
sleep 3
pmset displaysleepnow
sleep 10
echo ">> measuring reconnect + first sign after display sleep (fresh central):"
"$PROBE" --rounds 5 | grep -E "discover|connect|first sign|sign |ecdh |verify|reconnect"
echo "PASS if 'discover'/'connect+prepare'/'first sign' are small and sign succeeds."

hr; echo "3. SYSTEM SLEEP"; hr
echo "The Mac will SLEEP in 5 s. Wake it with a key press when you are ready."
echo "Execution resumes here automatically after wake."
sleep 5
pmset sleepnow
# ---- execution resumes after the Mac wakes ----
sleep 3
echo ">> measuring reconnect + first sign after system sleep (fresh central):"
"$PROBE" --rounds 5 | grep -E "discover|connect|first sign|sign |ecdh |verify|reconnect"
echo "PASS if a sign succeeds without restarting the watch app."

hr
echo "Done. Paste the output above into the report."
