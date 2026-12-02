#!/bin/bash
# Builds and runs the protocol-v4 cross-language check under $TMPDIR. It never
# writes into smartcard-poc/build/ or smartcard-poc/Agent/build/: those are the
# live installation and must keep working while this work is in progress.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/wu-protocol-v4.XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT

SDK="$(xcrun --show-sdk-path)"
TARGET="arm64-apple-macos13.0"

swiftc -O \
  -target "$TARGET" \
  -sdk "$SDK" \
  -framework Security \
  "$ROOT/Sources/Shared/TokenConstants.swift" \
  "$ROOT/Sources/Shared/KeyStore.swift" \
  "$ROOT/Sources/Shared/WatchProtocol.swift" \
  "$ROOT/Sources/Shared/WatchCounters.swift" \
  "$ROOT/Sources/Shared/WatchName.swift" \
  "$HERE/ProtocolCheck/main.swift" \
  -o "$TMPD/protocol-v4-check"

"$TMPD/protocol-v4-check"
