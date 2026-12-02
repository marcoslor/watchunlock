#!/bin/bash
#
# off-wrist-test.sh — R5 off-wrist user test. YOU run this (the agent cannot
# take the watch off the wrist). It verifies the two independent off-wrist
# gates:
#
#   1. Keystore: setUnlockedDeviceRequired(true) keys refuse to sign/ECDH once
#      the watch's keyguard locks (off-wrist).
#   2. App gate: the BLE service rejects sign/ECDH requests with a "gate:…"
#      reason (off-body / keyguard-locked) instead of performing the op.
#
# Preconditions:
#   - Watch app installed and its foreground service running (on wrist now).
#   - Watch connected over wireless adb.
#
# Usage:
#   1. Run this script with the watch ON your wrist. It records the baseline
#      (all ops PASS, gates empty).
#   2. When prompted, take the watch OFF and set it on a table. Wait ~10 s.
#   3. The script re-runs the self-test and a BLE sign; it prints the gate
#      states and whether the unlocked-required keys now FAIL.
#
set -euo pipefail

W="${WATCH_SERIAL:?set WATCH_SERIAL to the watch serial from adb devices}"
TAG=WatchUnlockSelfTest
SELFTEST="am startservice -a io.github.marcoslor.watchunlock.SELFTEST io.github.marcoslor.watchunlock/.WatchUnlockService"

say_baseline() {
  echo "== baseline (on wrist) =="
  adb -s "$W" logcat -c
  adb -s "$W" shell $SELFTEST >/dev/null
  sleep 3
  adb -s "$W" logcat -d -s "$TAG":I | grep -E "GATES|R8|PASS|FAIL"
}

echo "Step 1/2: baseline with the watch ON your wrist."
say_baseline
echo
echo "Step 2/2: take the watch OFF your wrist and set it on a table."
echo "           Wait ~10 s for off-body detection + keyguard lock, then press Enter."
read -r _

echo
echo "== off-wrist =="
adb -s "$W" logcat -c
adb -s "$W" shell $SELFTEST >/dev/null
sleep 3
adb -s "$W" logcat -d -s "$TAG":I | grep -E "GATES|R8|PASS|FAIL" || true

echo
echo "== BLE sign through the app gate (should be rejected) =="
if [[ -x ./BleProbe/build/BleProbe ]]; then
  ./BleProbe/build/BleProbe --rounds 1 2>&1 | grep -E "status|first sign|sign |verify" || true
  echo "(a 'gate:off-body' / 'gate:keyguard-locked' rejection, or sign failure, is the PASS condition)"
else
  echo "BleProbe not built. Run: (cd BleProbe && ./build.sh)"
fi

echo
echo "Expected off-wrist result:"
echo "  GATES onBody=false keyguardLocked=true ..."
echo "  FAIL watch-key-1-unlocked.signMessage  (UserNotAuthenticatedException)"
echo "  FAIL watch-key-2-unlocked.ecdh          (UserNotAuthenticatedException)"
echo "  PASS watch-key-1 / watch-key-2          (no unlock requirement — app gate handles them)"
echo "  BLE sign rejected with gate reason (off-body/keyguard-locked)."
