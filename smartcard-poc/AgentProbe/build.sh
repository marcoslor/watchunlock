#!/bin/bash
#
# Builds AgentProbe (XPC client for WatchUnlockAgent).
#
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"
DERIVED="$(pwd)/build"
mkdir -p "$DERIVED"
SDK="$(xcrun --show-sdk-path)"

echo "==> Compiling AgentProbe"
swiftc -O \
  -target arm64-apple-macos13.0 \
  -sdk "$SDK" \
  "$ROOT/Sources/Shared/XPCProtocol.swift" \
  main.swift \
  -o "$DERIVED/AgentProbe"

echo "==> Built $DERIVED/AgentProbe"
