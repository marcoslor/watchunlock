#!/bin/bash
# Packages WatchUnlock.app (Mac, ad hoc, in WatchUnlock-<VERSION>.dmg via
# scripts/build-dmg.sh) and app-release.apk (Wear OS, R8; signed with WATCHUNLOCK_KEYSTORE or the debug key) into dist/
# using the version from VERSION. Does not touch smartcard-poc/build/.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
DIST="$ROOT/dist"
mkdir -p "$DIST"

echo "==> Building WatchUnlock-$APP_VERSION.dmg (ad hoc)"
bash "$ROOT/scripts/build-dmg.sh"
MAC_DMG="$DIST/WatchUnlock-${APP_VERSION}.dmg"

echo "==> Building Wear OS APK ($APP_VERSION)"
(
  cd "$ROOT/watch-app"
  export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@17}"
  ./gradlew -q :app:assembleRelease
)
APK_OUT="$DIST/WatchUnlock-v${APP_VERSION}-wearos.apk"
cp "$ROOT/watch-app/app/build/outputs/apk/release/app-release.apk" "$APK_OUT"

echo "==> Packaged:"
ls -lh "$MAC_DMG" "$APK_OUT"
