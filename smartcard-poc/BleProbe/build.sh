#!/bin/bash
#
# Builds BleProbe (the R3 BLE measurement CLI).
#
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"
DERIVED="$(pwd)/build"
mkdir -p "$DERIVED"
SDK="$(xcrun --show-sdk-path)"

echo "==> Compiling BleProbe"
swiftc -O \
  -target arm64-apple-macos13.0 \
  -sdk "$SDK" \
  -framework CoreBluetooth \
  -framework Security \
  "$ROOT/Sources/Shared/WatchProtocol.swift" \
  "$ROOT/Sources/Shared/WatchBleCentral.swift" \
  "$ROOT/Sources/Shared/BleMeasure.swift" \
  "$ROOT/Sources/Shared/BleSoak.swift" \
  main.swift \
  -o "$DERIVED/BleProbe"

echo "==> Built $DERIVED/BleProbe"
