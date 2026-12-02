#!/bin/bash
# Builds and runs the K2 XPC policy check under $TMPDIR. It never writes into
# smartcard-poc/build/ or smartcard-poc/Agent/build/: those are the live
# installation and must keep working while this work is in progress.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/wu-xpc-policy.XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT

SDK="$(xcrun --show-sdk-path)"
TARGET="arm64-apple-macos13.0"

swiftc -O \
  -target "$TARGET" \
  -sdk "$SDK" \
  -framework Security \
  -framework CryptoKit \
  "$ROOT/Sources/Shared/XPCProtocol.swift" \
  "$HERE/XPCPolicyCheck/main.swift" \
  -o "$TMPD/xpc-policy-check"

"$TMPD/xpc-policy-check"
