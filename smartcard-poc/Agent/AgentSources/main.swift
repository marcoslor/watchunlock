import Foundation

// The standalone dev agent (smartcard-poc/Agent/build-agent.sh). The shipped
// agent is the app's own executable run as `WatchUnlock --agent` (MAC-21).
AgentMain.run(arguments: CommandLine.arguments)
