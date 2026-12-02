#!/bin/bash
#
# Ends the lock-screen test: turns the Agent's typing OFF and deactivates the
# token (SmartCardPoc --deactivate: removes the token config, keeps the
# certificates; the sc_auth pairing record stays but is inert without the card).
# Never runs --remove.
#
set -uo pipefail
cd "$(dirname "$0")"
GROUP="$HOME/Library/Application Support/WatchUnlock"  # KeyStore.storageDirectory() (MAC-11)
APP="$PWD/build/Debug/SmartCardPoc.app/Contents/MacOS/SmartCardPoc"

echo off > "$GROUP/agent-typing.txt" && echo "typing: off ($GROUP/agent-typing.txt)"
pkill -f 'Helper/pinhelper' 2>/dev/null && echo "stopped a running pinhelper" || true
"$APP" --deactivate
"$APP" --is-registered
