#!/bin/bash
# Renders every setup step offscreen to PNG, light and dark, for review
# (MAC-19). Builds under $TMPDIR, links only the pure setup view and machines,
# and never opens, installs or touches the app, the agent or the keychain.
#
#   macos/Tests/render-setup.sh [OUT_DIR]   (default: $TMPDIR/watchunlock-setup-renders)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${1:-${TMPDIR:-/tmp}/watchunlock-setup-renders}"
BIN="$(mktemp -d "${TMPDIR:-/tmp}/setuprender.XXXXXX")/SetupRender"
trap 'rm -rf "$(dirname "$BIN")"' EXIT

swiftc -O \
  -target arm64-apple-macos26.0 \
  "$ROOT/smartcard-poc/Sources/Shared/SetupStepMachine.swift" \
  "$ROOT/smartcard-poc/Sources/Shared/MacPairingMachine.swift" \
  "$ROOT/macos/Sources/DesignSystem.swift" \
  "$ROOT/macos/Sources/SetupFlowView.swift" \
  "$ROOT/macos/Tests/SetupRender/main.swift" \
  -o "$BIN"

"$BIN" "$OUT"
