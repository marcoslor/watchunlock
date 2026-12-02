#!/bin/bash
#
# off-wrist-test.sh — R5 off-wrist step. YOU must physically take the watch off
# its wrist (the agent cannot move it). The script then triggers the on-device
# self-test and prints the gate states + Keystore results.
#
# Expected when the watch is OFF the wrist (after ~15 s, so Wear OS locks it):
#   GATES onBody=false, keyguardLocked=true (usually)
#   watch-key-1-none-unlocked.signDigest  -> FAIL (unlocked-device-required key)
#   watch-key-2-unlocked.ecdh             -> FAIL (unlocked-device-required key)
#   the non-"-unlocked" keys may still work at the Keystore level, which is why
#   the app also enforces the off-body gate at the protocol layer.
#
# Usage: ./off-wrist-test.sh [WATCH_SERIAL]
#
set -euo pipefail
WATCH="${1:-${WATCH_SERIAL:?pass the watch serial from adb devices, or set WATCH_SERIAL}}"
PKG=io.github.marcoslor.watchunlock

command -v adb >/dev/null || { echo "adb not found"; exit 1; }
adb -s "$WATCH" get-state >/dev/null 2>&1 || { echo "watch $WATCH not connected"; exit 1; }

echo "Watch: $WATCH"
echo
echo "1) Keep the watch ON your wrist for ~5 s, then press Enter for the baseline self-test."
read -r
adb -s "$WATCH" shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true
adb -s "$WATCH" logcat -c
adb -s "$WATCH" shell am startservice -a io.github.marcoslor.watchunlock.SELFTEST "$PKG/.WatchUnlockService" >/dev/null
sleep 4
echo "--- ON-WRIST ---"
adb -s "$WATCH" logcat -d -s WatchUnlockSelfTest:* | sed 's/^.*WatchUnlockSelfTest: //'

echo
echo "2) Now TAKE THE WATCH OFF your wrist, put it on a table, and wait ~15 s"
echo "   (Wear OS locks itself when it detects it is off-body)."
read -r -p "Press Enter when it has been off your wrist for ~15 s... "
adb -s "$WATCH" logcat -c
adb -s "$WATCH" shell am startservice -a io.github.marcoslor.watchunlock.SELFTEST "$PKG/.WatchUnlockService" >/dev/null
sleep 4
echo "--- OFF-WRIST ---"
adb -s "$WATCH" logcat -d -s WatchUnlockSelfTest:* | sed 's/^.*WatchUnlockSelfTest: //'

echo
echo "3) Put the watch back on and unlock it. R5 passes if, off-wrist, the"
echo "   '-unlocked' keys FAIL and GATES show onBody=false; and on-wrist they PASS."
