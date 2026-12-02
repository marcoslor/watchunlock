#!/bin/bash
# K2 simulated end-to-end user journey check (pairing, calibration, login link,
# unlock + toast, gates, Needs attention, Pause, Uninstall).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$(mktemp -d "${TMPDIR:-/tmp}/mace2echeck.XXXXXX")/MacE2ECheck"
trap 'rm -rf "$(dirname "$BIN")"' EXIT

swiftc -O \
  -framework CryptoTokenKit \
  -framework Security \
  "$ROOT/Sources/Shared/TokenConstants.swift" \
  "$ROOT/Sources/Shared/KeyStore.swift" \
  "$ROOT/Sources/Shared/XPCProtocol.swift" \
  "$ROOT/Sources/Shared/WatchProtocol.swift" \
  "$ROOT/Sources/Shared/WatchSessionKey.swift" \
  "$ROOT/Sources/Shared/WatchCounters.swift" \
  "$ROOT/Sources/Shared/WatchName.swift" \
  "$ROOT/Sources/Shared/RangePolicy.swift" \
  "$ROOT/Sources/Shared/AgentStateStore.swift" \
  "$ROOT/Sources/Shared/MacPairingMachine.swift" \
  "$ROOT/Sources/Shared/SetupStepMachine.swift" \
  "$ROOT/Sources/Shared/SetupCalibrationMachine.swift" \
  "$ROOT/Sources/Shared/LoginLinkMachine.swift" \
  "$ROOT/Sources/Shared/MaintenanceMachine.swift" \
  "$ROOT/Sources/Shared/LockInputMonitorMachine.swift" \
  "$ROOT/Sources/Shared/WatchRequestRetryMachine.swift" \
  "$ROOT/Sources/Shared/BleLinkMachine.swift" \
  "$ROOT/Sources/App/CertBuilder.swift" \
  "$ROOT/Sources/App/TokenRegistrar.swift" \
  "$ROOT/Agent/AgentSources/LockMachine.swift" \
  "$ROOT/Tests/MacE2ECheck/main.swift" \
  -o "$BIN"

REPO_ROOT="$(cd "$ROOT/.." && pwd)" "$BIN"
