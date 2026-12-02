#!/bin/bash
# Builds the public release of WatchUnlock.app, signed ad hoc (no certificate,
# not notarized), and wraps it in dist/WatchUnlock-<VERSION>.dmg with an
# /Applications link. Then it mounts the DMG read-only and checks it:
#   - every bundle is signed ad hoc and `codesign --verify --deep --strict` passes;
#   - the token hash pinned in the app's Info.plist equals the token's arm64
#     CDHash (UNLOCK-18; the app's own executable is the agent, MAC-21);
#   - there is no separate helper bundle (no Contents/Helpers, MAC-21);
#   - no file in it contains a word from the maintainer's local list of
#     names that must not ship (one per line, in .git/info/forbidden-words,
#     which git never commits; WATCHUNLOCK_FORBIDDEN_WORDS names another file).
#     With no list, the check is skipped and says so.
#
# It never installs, launches or registers the app: the mounted copy is hidden
# from Finder (-nobrowse) and unregistered from LaunchServices before detach,
# like macos/build.sh does with its output. No sudo, launchctl or sc_auth.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
DIST="$ROOT/dist"
DMG="$DIST/WatchUnlock-${APP_VERSION}.dmg"
VOLNAME="WatchUnlock ${APP_VERSION}"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

fail() { echo "build-dmg: FAIL: $*" >&2; exit 1; }

echo "==> Building WatchUnlock.app $APP_VERSION, ad hoc"
# Ad hoc even when a signing certificate is in the keychain.
env -u CODE_SIGN_IDENTITY -u WATCHUNLOCK_SIGNING_IDENTITY \
  WATCHUNLOCK_AD_HOC=1 CONFIGURATION=Release bash "$ROOT/macos/build.sh"
APP="$ROOT/macos/build/Release/WatchUnlock.app"

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/wu-dmg.XXXXXX")"
MOUNT="$TMPD/mnt"
cleanup() {
  if [[ -d "$MOUNT/WatchUnlock.app" ]]; then
    "$LSREGISTER" -u "$MOUNT/WatchUnlock.app" >/dev/null 2>&1 || true
  fi
  hdiutil detach "$MOUNT" -quiet >/dev/null 2>&1 || hdiutil detach "$MOUNT" -force -quiet >/dev/null 2>&1 || true
  rm -rf "$TMPD"
}
trap cleanup EXIT

echo "==> Staging"
STAGE="$TMPD/stage"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/WatchUnlock.app"
ln -s /Applications "$STAGE/Applications"

echo "==> Creating $DMG"
mkdir -p "$DIST"
rm -f "$DMG"
hdiutil create -quiet -volname "$VOLNAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
rm -rf "$STAGE"

echo "==> Verifying the DMG"
hdiutil verify -quiet "$DMG"
mkdir -p "$MOUNT"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$MOUNT" "$DMG"
M_APP="$MOUNT/WatchUnlock.app"
M_EXT="$M_APP/Contents/PlugIns/WatchUnlockToken.appex"

[[ -d "$M_APP" ]] || fail "WatchUnlock.app missing from the DMG"
[[ "$(readlink "$MOUNT/Applications")" == "/Applications" ]] || fail "the Applications link is missing"

codesign --verify --deep --strict "$M_APP" || fail "codesign --verify --deep --strict"
for bundle in "$M_EXT" "$M_APP"; do
  # Captured first: grep -q closing the pipe early would fail it under pipefail.
  info="$(codesign -dv "$bundle" 2>&1 || true)"
  grep -qx "Signature=adhoc" <<<"$info" || fail "$(basename "$bundle") is not signed ad hoc"
done

TOKEN_CDHASH="$(codesign -d -vvv --arch arm64 "$M_EXT" 2>&1 | sed -n 's/^CDHash=//p')"
PINNED="$(/usr/libexec/PlistBuddy -c "Print :WatchUnlockTokenCDHash" "$M_APP/Contents/Info.plist")"
[[ "$TOKEN_CDHASH" =~ ^[0-9a-f]{40}$ ]] || fail "could not read the token's CDHash"
[[ "$PINNED" == "$TOKEN_CDHASH" ]] || fail "app pin $PINNED != token CDHash $TOKEN_CDHASH"
[[ ! -e "$M_APP/Contents/Helpers" ]] || fail "the app ships a separate agent (MAC-21)"
echo "    token CDHash pinned in the app: $PINNED"

WORDS_FILE="${WATCHUNLOCK_FORBIDDEN_WORDS:-$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)/info/forbidden-words}"
if [[ -s "$WORDS_FILE" ]]; then
  WORDS=0
  while IFS= read -r word || [[ -n "$word" ]]; do
    [[ -n "$word" && "$word" != \#* ]] || continue
    WORDS=$((WORDS + 1))
    # grep exits 1 on no match, which is the pass; >1 is an error.
    set +e
    MATCHES="$(grep -r -i -a -l -F -- "$word" "$MOUNT")"
    rc=$?
    set -e
    [[ $rc -le 1 ]] || fail "could not search the DMG (grep exit $rc)"
    HITS="$(grep -c . <<<"$MATCHES" || true)"
    [[ "$HITS" == "0" ]] || fail "$HITS file(s) in the DMG contain forbidden word #$WORDS from $WORDS_FILE"
  done <"$WORDS_FILE"
  echo "    files containing a forbidden word: 0 ($WORDS word(s) checked)"
else
  echo "    forbidden-words check skipped: no list at $WORDS_FILE"
fi

echo "==> Built $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' '))"
