#!/bin/bash
#
# Builds the SmartCardPoc app + token extension from the command line.
#
# Usage:
#   ./build.sh
#
# Code signing: uses the CODE_SIGN_IDENTITY env var if set. Otherwise
# xcodebuild signs ad-hoc ("Sign to Run Locally"), because its Manual signing
# mode for macOS still requires a provisioning profile. If the keychain has
# the same "WatchUnlock Local Signing" identity that Agent/build-agent.sh uses,
# the extension and then the app are re-signed with it, each with its own
# entitlements, so the token and the agent carry the same certificate
# (UNLOCK-18, -19). Without that identity everything stays ad hoc and the
# agent will refuse the token's XPC connection (UNLOCK-18).
#
set -euo pipefail
# The self-signed code-signing certificate to use (README: "Create a signing certificate").
SIGNING_NAME="${WATCHUNLOCK_SIGNING_IDENTITY:-WatchUnlock Local Signing}"
cd "$(dirname "$0")"

IDENTITY="${CODE_SIGN_IDENTITY:-}"
RESIGN_IDENTITY=""

if [[ -z "$IDENTITY" ]]; then
  # Detect the agent's identity exactly as Agent/build-agent.sh does.
  # Capture first: grep -q closing the pipe early under pipefail could make a
  # present identity look missing, and silently ship an ad-hoc token.
  IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  if grep -qF "\"$SIGNING_NAME\"" <<<"$IDENTITIES"; then
    RESIGN_IDENTITY="$SIGNING_NAME"
    echo "==> Found local codesigning identity: '$RESIGN_IDENTITY'"
    echo "    (xcodebuild Manual signing needs a profile, so we build ad-hoc and"
    echo "     re-sign the products with this identity below.)"
  else
    echo "==> No codesigning identity found."
    echo "WARNING: the app and token stay ad-hoc signed; the agent will refuse"
    echo "WARNING: the token's XPC connection (UNLOCK-18). Install"
    echo "WARNING: '$SIGNING_NAME' in the keychain and rebuild."
  fi
  # Ad-hoc signing ("Sign to Run Locally") needs no provisioning profile.
  IDENTITY="-"
fi

echo "==> Using CODE_SIGN_IDENTITY: $IDENTITY"

DERIVED="$(pwd)/build"

xcodebuild \
  -project SmartCardPoc.xcodeproj \
  -target SmartCardPoc \
  -configuration Debug \
  -sdk macosx \
  SYMROOT="$DERIVED" \
  OBJROOT="$DERIVED/obj" \
  CODE_SIGN_IDENTITY="$IDENTITY" \
  CODE_SIGN_STYLE=Manual \
  build

APP="$DERIVED/Debug/SmartCardPoc.app"
EXT="$APP/Contents/PlugIns/SmartCardPocToken.appex"

if [[ -n "$RESIGN_IDENTITY" ]]; then
  echo "==> Re-signing extension and app with '$RESIGN_IDENTITY'"
  # Inner bundle first: the app's signature seals the embedded extension.
  codesign --force --sign "$RESIGN_IDENTITY" \
    --entitlements Extension/SmartCardPocToken.entitlements "$EXT"
  codesign --force --sign "$RESIGN_IDENTITY" \
    --entitlements App/SmartCardPoc.entitlements "$APP"
  echo "==> Signature details:"
  codesign -dv "$EXT" 2>&1 | grep -E "Signature|Identifier|Authority" || true
  codesign -dv "$APP" 2>&1 | grep -E "Signature|Identifier|Authority" || true
fi

echo ""
echo "==> Build finished."
echo "    App:  $APP"
echo "    Ext:  $EXT"
