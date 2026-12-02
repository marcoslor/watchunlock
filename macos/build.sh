#!/bin/bash
#
# Builds WatchUnlock.app with its embedded WatchUnlockToken.appex and
# WatchUnlockAgent.app (SMAppService LaunchAgent), signed with one stable
# certificate ("WatchUnlock Local Signing" or CODE_SIGN_IDENTITY).
#
# Does NOT touch smartcard-poc/build/ or smartcard-poc/Agent/build/.
set -euo pipefail
# The self-signed code-signing certificate to use (README: "Create a signing certificate").
SIGNING_NAME="${WATCHUNLOCK_SIGNING_IDENTITY:-WatchUnlock Local Signing}"
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"
POC="$ROOT/smartcard-poc"

APP_VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
CONFIG="${CONFIGURATION:-Release}"
DERIVED="$PWD/build"

IDENTITY="${CODE_SIGN_IDENTITY:-}"
RESIGN_IDENTITY=""
if [[ -z "$IDENTITY" ]]; then
  IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  if grep -qF "\"$SIGNING_NAME\"" <<<"$IDENTITIES"; then
    RESIGN_IDENTITY="$SIGNING_NAME"
  else
    echo "WARNING: '$SIGNING_NAME' not found; leaving bundles ad-hoc."
  fi
  IDENTITY="-"
fi

# Start from a clean bundle, so files a rename left behind (an old LaunchAgent
# plist) never ship.
rm -rf "$DERIVED/$CONFIG/WatchUnlock.app"

echo "==> Building WatchUnlock.app v$APP_VERSION ($CONFIG)"
xcodebuild \
  -project WatchUnlock.xcodeproj \
  -target WatchUnlock \
  -configuration "$CONFIG" \
  -sdk macosx \
  MARKETING_VERSION="$APP_VERSION" \
  SYMROOT="$DERIVED" \
  OBJROOT="$DERIVED/obj" \
  CODE_SIGN_IDENTITY="$IDENTITY" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGNING_ALLOWED=NO \
  build

APP="$DERIVED/$CONFIG/WatchUnlock.app"
EXT="$APP/Contents/PlugIns/WatchUnlockToken.appex"
HELPERS="$APP/Contents/Helpers"
AGENT_APP="$HELPERS/WatchUnlockAgent.app"
LAUNCH_AGENTS="$APP/Contents/Library/LaunchAgents"

mkdir -p "$AGENT_APP/Contents/MacOS" "$LAUNCH_AGENTS"

echo "==> Building embedded WatchUnlockAgent.app"
SDK="$(xcrun --show-sdk-path)"
swiftc -O \
  -target arm64-apple-macos13.0 \
  -sdk "$SDK" \
  -framework CoreBluetooth \
  -framework Security \
  -framework AppKit \
  -framework SwiftUI \
  -framework IOKit \
  "$POC/Sources/Shared/TokenConstants.swift" \
  "$POC/Sources/Shared/RemoteSigner.swift" \
  "$POC/Sources/Shared/KeyStore.swift" \
  "$POC/Sources/Shared/XPCProtocol.swift" \
  "$POC/Sources/Shared/X963KDF.swift" \
  "$POC/Sources/Shared/WatchProtocol.swift" \
  "$POC/Sources/Shared/BleLinkMachine.swift" \
  "$POC/Sources/Shared/WatchRequestRetryMachine.swift" \
  "$POC/Sources/Shared/LockInputMonitorMachine.swift" \
  "$POC/Sources/Shared/WatchBleCentral.swift" \
  "$POC/Sources/Shared/WatchSessionKey.swift" \
  "$POC/Sources/Shared/WatchCounters.swift" \
  "$POC/Sources/Shared/WatchName.swift" \
  "$POC/Sources/Shared/RangePolicy.swift" \
  "$POC/Sources/Shared/AgentStateStore.swift" \
  "$POC/Sources/Shared/UnlockToastPanel.swift" \
  "$POC/Sources/Shared/WatchRemoteSigner.swift" \
  "$POC/Sources/Shared/BleMeasure.swift" \
  "$POC/Sources/App/CertBuilder.swift" \
  "$POC/Agent/AgentSources/AgentXPC.swift" \
  "$POC/Agent/AgentSources/Pairing.swift" \
  "$POC/Agent/AgentSources/LockMachine.swift" \
  "$POC/Sources/Shared/TypingTarget.swift" \
  "$POC/Agent/AgentSources/LockWatcher.swift" \
  "$POC/Agent/AgentSources/LatencyMeasure.swift" \
  "$POC/Agent/AgentSources/RssiCalibration.swift" \
  "$POC/Agent/AgentSources/RegistrationRepair.swift" \
  "$POC/Agent/AgentSources/main.swift" \
  -o "$AGENT_APP/Contents/MacOS/WatchUnlockAgent"

cp "$POC/Agent/Info.plist" "$AGENT_APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" "$AGENT_APP/Contents/Info.plist"
cp "App/io.github.marcoslor.watchunlock.agent.plist" "$LAUNCH_AGENTS/io.github.marcoslor.watchunlock.agent.plist"

# xcodebuild doesn't sign (CODE_SIGNING_ALLOWED=NO): Xcode 27 refuses an
# app-group entitlement without a provisioning profile, so codesign below
# signs all three bundles with their entitlements instead (MAC-10).
SIGN_WITH="${RESIGN_IDENTITY:-$IDENTITY}"
echo "==> Signing WatchUnlockToken.appex, WatchUnlockAgent.app, and WatchUnlock.app with '$SIGN_WITH'"
codesign --force --sign "$SIGN_WITH" --entitlements Extension/WatchUnlockToken.entitlements "$EXT"
codesign --force --sign "$SIGN_WITH" --entitlements "$POC/Agent/Agent.entitlements" "$AGENT_APP"
codesign --force --sign "$SIGN_WITH" --entitlements App/WatchUnlock.entitlements "$APP"

echo "==> Signatures:"
codesign -dv "$EXT" 2>&1 | grep -E "Identifier|Authority|Signature" || true
codesign -dv "$AGENT_APP" 2>&1 | grep -E "Identifier|Authority|Signature" || true
codesign -dv "$APP" 2>&1 | grep -E "Identifier|Authority|Signature" || true
# Keep this copy out of LaunchServices: registered next to the installed app, a
# build with other bundle ids made ctkd stop finding the installed card's keys
# (E2E-33 failed, 2026-12-02). Install by copying to /Applications.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$APP" >/dev/null 2>&1 || true
echo "==> Built $APP"
