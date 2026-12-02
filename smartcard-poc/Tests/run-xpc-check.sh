#!/bin/bash
# Builds and runs the K2 XPC policy check under $TMPDIR. It never writes into
# smartcard-poc/build/ or smartcard-poc/Agent/build/: those are the live
# installation and must keep working while this work is in progress.
#
# It also signs throwaway app-shaped bundles ad hoc (codesign -s -, no
# keychain) so the check can validate a real bundle's cdhash and sealed pin
# (UNLOCK-18, -19). Nothing is installed, registered or launched.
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

PIN="0123456789abcdef0123456789abcdef01234567"

# make_agent <bundle> <identifier>: an ad hoc signed bundle shaped like
# WatchUnlock.app, whose own executable is the agent (MAC-21), with the pin
# sealed in its Info.plist.
make_agent() {
  local bundle="$1" ident="$2"
  mkdir -p "$bundle/Contents/MacOS"
  cp /usr/bin/true "$bundle/Contents/MacOS/WatchUnlock"
  cp "$ROOT/Agent/Info.plist" "$bundle/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleExecutable WatchUnlock" "$bundle/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $ident" "$bundle/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Add :WatchUnlockTokenCDHash string $PIN" "$bundle/Contents/Info.plist"
  codesign --force --sign - --identifier "$ident" "$bundle" 2>/dev/null
}

SIGNED="$TMPD/signed/WatchUnlock.app"
TAMPERED="$TMPD/tampered/WatchUnlock.app"
OTHER="$TMPD/other/WatchUnlock.app"
make_agent "$SIGNED" io.github.marcoslor.watchunlock
make_agent "$TAMPERED" io.github.marcoslor.watchunlock
/usr/libexec/PlistBuddy -c "Set :WatchUnlockTokenCDHash fedcba9876543210fedcba9876543210fedcba98" "$TAMPERED/Contents/Info.plist"
# The pre-MAC-21 helper's identifier must no longer be accepted.
make_agent "$OTHER" io.github.marcoslor.watchunlock.agent

CDHASH="$(codesign -dvvv "$SIGNED" 2>&1 | sed -n 's/^CDHash=//p')"

"$TMPD/xpc-policy-check" "$SIGNED" "$CDHASH" "$PIN" "$TAMPERED" "$OTHER"
