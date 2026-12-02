#!/bin/bash
#
# Builds a standalone WatchUnlockAgent .app for development only. The shipped
# app runs the same code as `WatchUnlock --agent` (MAC-21); this bundle has a
# different identity, so the shipped token won't accept it as its peer.
# Compiled with swiftc directly (no xcodeproj). Ad-hoc signing.
#
set -euo pipefail
# The self-signed code-signing certificate to use (README: "Create a signing certificate").
SIGNING_NAME="${WATCHUNLOCK_SIGNING_IDENTITY:-WatchUnlock Local Signing}"
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"

DERIVED="$(pwd)/build"
APP="$DERIVED/WatchUnlockAgent.app"
mkdir -p "$APP/Contents/MacOS"

SDK="$(xcrun --show-sdk-path)"
TARGET="arm64-apple-macos13.0"

echo "==> Compiling WatchUnlockAgent"
swiftc -O \
  -target "$TARGET" \
  -sdk "$SDK" \
  -framework CoreBluetooth \
  -framework Security \
  -framework AppKit \
  -framework SwiftUI \
  -framework IOKit \
  "$ROOT/Sources/Shared/TokenConstants.swift" \
  "$ROOT/Sources/Shared/RemoteSigner.swift" \
  "$ROOT/Sources/Shared/KeyStore.swift" \
  "$ROOT/Sources/Shared/XPCProtocol.swift" \
  "$ROOT/Sources/Shared/X963KDF.swift" \
  "$ROOT/Sources/Shared/WatchProtocol.swift" \
  "$ROOT/Sources/Shared/BleLinkMachine.swift" \
  "$ROOT/Sources/Shared/WatchRequestRetryMachine.swift" \
  "$ROOT/Sources/Shared/LockInputMonitorMachine.swift" \
  "$ROOT/Sources/Shared/WatchBleCentral.swift" \
  "$ROOT/Sources/Shared/WatchSessionKey.swift" \
  "$ROOT/Sources/Shared/WatchCounters.swift" \
  "$ROOT/Sources/Shared/WatchName.swift" \
  "$ROOT/Sources/Shared/RangePolicy.swift" \
  "$ROOT/Sources/Shared/AgentStateStore.swift" \
  "$ROOT/Sources/Shared/UnlockToastPanel.swift" \
  "$ROOT/Sources/Shared/WatchRemoteSigner.swift" \
  "$ROOT/Sources/Shared/BleMeasure.swift" \
  "$ROOT/Sources/App/CertBuilder.swift" \
  AgentSources/AgentXPC.swift \
  AgentSources/Pairing.swift \
  AgentSources/LockMachine.swift \
  "$ROOT/Sources/Shared/TypingTarget.swift" \
  AgentSources/LockWatcher.swift \
  AgentSources/LatencyMeasure.swift \
  AgentSources/RssiCalibration.swift \
  AgentSources/RegistrationRepair.swift \
  AgentSources/AgentAppDelegate.swift \
  AgentSources/AgentMain.swift \
  AgentSources/main.swift \
  -o "$APP/Contents/MacOS/WatchUnlockAgent"

cp Info.plist "$APP/Contents/Info.plist"

# Sign the bundle. Prefer the machine's stable local signing identity so the
# Bluetooth TCC grant can persist across rebuilds; fall back to ad-hoc.
IDENTITY="${CODE_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$SIGNING_NAME\""; then
    IDENTITY="$SIGNING_NAME"
  else
    IDENTITY="-"
  fi
fi

# The app-group entitlement lets the sandboxed token look up the Agent's
# app-group-prefixed Mach service. Files are NOT shared through the app-group
# container: with SIP on, a build without a validated app group can't read it
# (MAC-11). See KeyStore.storageDirectory().
codesign --force --sign "$IDENTITY" --entitlements Agent.entitlements "$APP"
echo "==> Built $APP (signed with: $IDENTITY)"
codesign -dv "$APP" 2>&1 | grep -E "Signature|Identifier|Authority" || true
