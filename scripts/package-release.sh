#!/bin/bash
# Packages WatchUnlock.app (Mac) and app-debug.apk (Wear OS) into dist/
# using the version from VERSION. Does not touch smartcard-poc/build/.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
DIST="$ROOT/dist"
mkdir -p "$DIST"

echo "==> Building WatchUnlock.app ($APP_VERSION)"
CONFIGURATION=Release bash "$ROOT/macos/build.sh"
MAC_ZIP="$DIST/WatchUnlock-v${APP_VERSION}-macOS.zip"
rm -f "$MAC_ZIP"
ditto -c -k --keepParent "$ROOT/macos/build/Release/WatchUnlock.app" "$MAC_ZIP"

echo "==> Building Wear OS APK ($APP_VERSION)"
(
  cd "$ROOT/watch-app"
  export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@17}"
  ./gradlew -q :app:assembleDebug
)
APK_OUT="$DIST/WatchUnlock-v${APP_VERSION}-wearos.apk"
cp "$ROOT/watch-app/app/build/outputs/apk/debug/app-debug.apk" "$APK_OUT"

echo "==> Packaged:"
ls -lh "$MAC_ZIP" "$APK_OUT"
