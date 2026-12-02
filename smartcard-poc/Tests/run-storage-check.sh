#!/bin/bash
# K2 storage check (MAC-11, UNLOCK-23). Compiles into $TMPDIR and never
# touches smartcard-poc/build/ or the live storage folder's contents.
#
# The binary is signed with the app-group entitlement, like the app and the
# agent, so containerURL(forSecurityApplicationGroupIdentifier:) behaves as it
# does for them.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMPD="$(mktemp -d "${TMPDIR:-/tmp}/wu-storage.XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT

swiftc -O \
  "$ROOT/Sources/Shared/TokenConstants.swift" \
  "$ROOT/Sources/Shared/KeyStore.swift" \
  "$ROOT/Tests/StorageCheck/main.swift" \
  -o "$TMPD/StorageCheck"
codesign --force --sign - --entitlements "$ROOT/Agent/Agent.entitlements" "$TMPD/StorageCheck" 2>/dev/null

"$TMPD/StorageCheck"
