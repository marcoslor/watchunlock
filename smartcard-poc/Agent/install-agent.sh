#!/bin/bash
#
# Installs the WatchUnlockAgent as a per-user LaunchAgent and bootstraps it into
# the GUI login session. Does NOT touch sudo or system daemons.
#
# Usage: ./install-agent.sh [SERVICE_NAME]
#   SERVICE_NAME defaults to the app-group-prefixed Mach service name in
#   TokenConstants.agentMachServiceName. Pass a global name to test the
#   temporary-exception fallback (the extension entitlement must match).
#
set -euo pipefail
cd "$(dirname "$0")"

./build-agent.sh

LABEL="io.github.marcoslor.watchunlock.agent"
SERVICE_NAME="${1:-group.io.github.marcoslor.watchunlock.agent}"
EXEC="$(cd build/WatchUnlockAgent.app/Contents/MacOS && pwd)/WatchUnlockAgent"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs"
mkdir -p "$LOG" "$HOME/Library/LaunchAgents"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$EXEC</string>
	</array>
	<key>MachServices</key>
	<dict>
		<key>$SERVICE_NAME</key>
		<true/>
	</dict>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
	<key>ProcessType</key>
	<string>Interactive</string>
	<key>LimitLoadToSessionType</key>
	<string>Aqua</string>
	<key>StandardOutPath</key>
	<string>$LOG/$LABEL.out.log</string>
	<key>StandardErrorPath</key>
	<string>$LOG/$LABEL.err.log</string>
</dict>
</plist>
EOF

echo "==> Bootstrapping $LABEL (service $SERVICE_NAME) into gui/$(id -u)"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"

sleep 1
echo "==> Status:"
launchctl print "gui/$(id -u)/$LABEL" | grep -E "state|pid|mach" || true
echo ""
echo "Installed. Logs: $LOG/$LABEL.{out,err}.log"
