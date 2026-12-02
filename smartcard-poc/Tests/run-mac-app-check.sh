#!/bin/bash
# K2 Mac app state, range policy and pairing machine check. Compiles into
# $TMPDIR and never touches smartcard-poc/build/.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$(mktemp -d "${TMPDIR:-/tmp}/macappcheck.XXXXXX")/MacAppStateCheck"
trap 'rm -rf "$(dirname "$BIN")"' EXIT

swiftc -O \
  "$ROOT/Sources/Shared/TokenConstants.swift" \
  "$ROOT/Sources/Shared/KeyStore.swift" \
  "$ROOT/Sources/Shared/WatchName.swift" \
  "$ROOT/Sources/Shared/RangePolicy.swift" \
  "$ROOT/Sources/Shared/AgentStateStore.swift" \
  "$ROOT/Sources/Shared/MacPairingMachine.swift" \
  "$ROOT/Sources/Shared/SetupStepMachine.swift" \
  "$ROOT/Sources/Shared/SetupCalibrationMachine.swift" \
  "$ROOT/Sources/Shared/LoginLinkMachine.swift" \
  "$ROOT/Sources/Shared/MaintenanceMachine.swift" \
  "$ROOT/Sources/Shared/AppMode.swift" \
  "$ROOT/Sources/Shared/LockInputMonitorMachine.swift" \
  "$ROOT/Sources/Shared/WatchRequestRetryMachine.swift" \
  "$ROOT/Sources/Shared/BleLinkMachine.swift" \
  "$ROOT/Tests/MacAppStateCheck/main.swift" \
  -o "$BIN"

"$BIN"
