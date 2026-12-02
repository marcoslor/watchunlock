#!/bin/bash
#
# Builds TokenProbe (the keychain -> token -> extension -> agent test client).
#
set -euo pipefail
cd "$(dirname "$0")"

DERIVED="$(pwd)/build"
mkdir -p "$DERIVED"
SDK="$(xcrun --show-sdk-path)"

echo "==> Compiling TokenProbe"
swiftc -O \
  -target arm64-apple-macos13.0 \
  -sdk "$SDK" \
  TokenProbe.swift \
  -o "$DERIVED/TokenProbe"

echo "==> Built $DERIVED/TokenProbe"
