#!/bin/bash
#
# Prepares the REAL lock-screen unlock test (watch-gated typing + keys on the watch).
# For the parent session / the user only. This script does NOT run sudo or sc_auth:
# it prints the exact pairing commands for you to run.
#
#   1. builds the app + extension and (re)installs the Agent
#   2. makes sure the Mac is paired with the watch (runs WatchUnlockAgent --pair if not)
#   3. registers the token with --keys-from-watch and prints the identity hash
#   4. turns the Agent's typing mode ON
#
# Undo with ./stop-test.sh (typing off + SmartCardPoc --deactivate).
#
set -euo pipefail
cd "$(dirname "$0")"
GROUP="$HOME/Library/Application Support/WatchUnlock"  # KeyStore.storageDirectory() (MAC-11)
APP="$PWD/build/Debug/SmartCardPoc.app/Contents/MacOS/SmartCardPoc"
AGENT_APP="$PWD/Agent/build/WatchUnlockAgent.app"
AGENT="$AGENT_APP/Contents/MacOS/WatchUnlockAgent"

echo "==> 1/4 Build app + extension, install Agent"
./build.sh >/tmp/watchunlock-build.log 2>&1 || { echo "build failed, see /tmp/watchunlock-build.log"; exit 1; }
# Typing stays OFF while we set things up.
mkdir -p "$GROUP"; echo off > "$GROUP/agent-typing.txt"
Agent/install-agent.sh >/dev/null
sleep 2

echo "==> 2/4 Watch pairing (transport authentication)"
set +e
"$AGENT" --status; st=$?
set -e
if [[ $st -eq 2 ]]; then
  echo "    Not paired. On the watch: open WatchUnlock → \"Pair new Mac\". Then compare the codes."
  read -r -p "    Press Return when the watch shows \"Pairing open\"… " _
  "$AGENT" --pair
  "$AGENT" --status
elif [[ $st -ne 0 ]]; then
  echo "    The watch did not answer. Is the WatchUnlock service running (and the watch on your wrist, unlocked)?"
  exit 1
fi

echo "==> 3/4 Register the token from the watch keys"
"$AGENT" --approve-test   # the watch only signs within 15 s of an approval
OUT="$("$APP" --keys-from-watch)"
echo "$OUT" | sed 's/^/    /'
HASH="$(echo "$OUT" | sed -n 's/^HASH=//p')"
[[ -n "$HASH" ]] || { echo "registration failed"; exit 1; }
"$APP" --is-registered

echo "==> 4/4 Typing mode ON (the Agent types the throwaway PIN only after the watch approves)"
echo on > "$GROUP/agent-typing.txt"
AX="$(/usr/bin/log show --last 10m --predicate 'subsystem == "io.github.marcoslor.watchunlock.agent" AND category == "lock"' --style compact 2>/dev/null | grep -o 'axTrusted=[a-z]*' | tail -1 || true)"
echo "    Agent accessibility: ${AX:-unknown}"
if [[ "$AX" != "axTrusted=true" ]]; then
  echo "    !! Typing needs Accessibility for WatchUnlockAgent:"
  echo "       System Settings → Privacy & Security → Accessibility → + → $AGENT_APP"
  echo "       then: launchctl kickstart -k gui/$(id -u)/io.github.marcoslor.watchunlock.agent"
fi

cat <<MSG

================================================================================
 Identity hash to pair (login key on the watch):  $HASH

 Run these yourself (they need sudo; this script does not run them):

   sc_auth list -u "\$USER"                                   # see existing pairings
   sudo sc_auth unpair -u "\$USER" -h <each OLD hash listed>  # e.g. <old hash>
   sudo sc_auth pair   -u "\$USER" -h $HASH

 Then: lock the screen (⌃⌘Q), let the display sleep, press a key.
   Expected: watch buzzes + "Unlocking <Mac>", Agent types x⏎, Mac unlocks.
   Take the watch OFF (or enable bedtime) and retry: the Agent must NOT type.

 Watch it:  /usr/bin/log stream --predicate 'subsystem == "io.github.marcoslor.watchunlock.agent"'

 !! While this is active, a key press unlocks the Mac whenever the watch approves.
 !! When done:  ./stop-test.sh        (typing off + token deactivated)
================================================================================
MSG
