#!/bin/bash
#
# Removes the WatchUnlockAgent LaunchAgent (bootout + delete plist). Leaves the
# built bundle and the token keys untouched.
#
set -euo pipefail
LABEL="io.github.marcoslor.watchunlock.agent"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

echo "==> Booting out $LABEL from gui/$(id -u)"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || {
  echo "    (not currently loaded)"
}
rm -f "$PLIST"
echo "==> Removed $PLIST"
launchctl print "gui/$(id -u)/$LABEL" 2>/dev/null || echo "==> Confirmed: not loaded"
