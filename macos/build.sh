#!/bin/bash
#
# Builds WatchUnlock.app with its embedded WatchUnlockToken.appex, signed with
# one stable certificate ("WatchUnlock Local Signing" or CODE_SIGN_IDENTITY).
# The agent is the app's own executable run as `WatchUnlock --agent` (MAC-21).
#
# WATCHUNLOCK_AD_HOC=1 signs everything ad hoc even when a certificate exists
# (the public release, scripts/build-dmg.sh). Either way the token's cdhash is
# pinned in the app's Info.plist before the app is signed (UNLOCK-18).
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
if [[ "${WATCHUNLOCK_AD_HOC:-0}" == "1" ]]; then
  echo "==> WATCHUNLOCK_AD_HOC=1: signing ad hoc"
  IDENTITY="-"
elif [[ -z "$IDENTITY" ]]; then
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
LAUNCH_AGENTS="$APP/Contents/Library/LaunchAgents"

mkdir -p "$LAUNCH_AGENTS"
cp "App/io.github.marcoslor.watchunlock.agent.plist" "$LAUNCH_AGENTS/io.github.marcoslor.watchunlock.agent.plist"

# xcodebuild doesn't sign (CODE_SIGNING_ALLOWED=NO): Xcode 27 refuses an
# app-group entitlement without a provisioning profile, so codesign below
# signs all three bundles with their entitlements instead (MAC-10).
SIGN_WITH="${RESIGN_IDENTITY:-$IDENTITY}"
echo "==> Signing WatchUnlockToken.appex and WatchUnlock.app with '$SIGN_WITH'"
codesign --force --sign "$SIGN_WITH" --entitlements Extension/WatchUnlockToken.entitlements "$EXT"
# Pin the token's code hash in the app before the app is signed, so the app's
# own signature seals it (UNLOCK-18); the agent is the app's executable. The
# agent runs on arm64, so the arm64 slice's hash is the one the token runs with.
TOKEN_CDHASH="$(codesign -d -vvv --arch arm64 "$EXT" 2>&1 | sed -n 's/^CDHash=//p')"
if [[ ! "$TOKEN_CDHASH" =~ ^[0-9a-f]{40}$ ]]; then
  echo "ERROR: could not read the token's arm64 CDHash" >&2
  exit 1
fi
/usr/libexec/PlistBuddy -c "Delete :WatchUnlockTokenCDHash" "$APP/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :WatchUnlockTokenCDHash string $TOKEN_CDHASH" "$APP/Contents/Info.plist"
codesign --force --sign "$SIGN_WITH" --entitlements App/WatchUnlock.entitlements "$APP"

PINNED="$(/usr/libexec/PlistBuddy -c "Print :WatchUnlockTokenCDHash" "$APP/Contents/Info.plist")"
if [[ "$PINNED" != "$(codesign -d -vvv --arch arm64 "$EXT" 2>&1 | sed -n 's/^CDHash=//p')" ]]; then
  echo "ERROR: the app's pinned token hash is not the signed token's CDHash" >&2
  exit 1
fi
codesign --verify --deep --strict "$APP"
echo "==> Token cdhash pinned in the app: $PINNED"

echo "==> Signatures:"
codesign -dv "$EXT" 2>&1 | grep -E "Identifier|Authority|Signature" || true
codesign -dv "$APP" 2>&1 | grep -E "Identifier|Authority|Signature" || true
# Keep this copy out of LaunchServices: registered next to the installed app, a
# build with other bundle ids made ctkd stop finding the installed card's keys
# (E2E-33 failed, 2026-12-02). Install by copying to /Applications.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$APP" >/dev/null 2>&1 || true
echo "==> Built $APP"
