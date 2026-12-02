#!/bin/bash
# Builds and runs the K2 lock-machine check under $TMPDIR. It never writes into
# smartcard-poc/build/ or smartcard-poc/Agent/build/: those are the live
# installation and must keep working while this work is in progress.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/wu-lock-machine.XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT

SDK="$(xcrun --show-sdk-path)"
TARGET="arm64-apple-macos13.0"

swiftc -O \
  -target "$TARGET" \
  -sdk "$SDK" \
  "$ROOT/Agent/AgentSources/LockMachine.swift" \
  "$HERE/LockMachineCheck/main.swift" \
  -o "$TMPD/lock-machine-check"

"$TMPD/lock-machine-check"
