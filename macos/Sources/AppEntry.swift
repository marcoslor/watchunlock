import AppKit

/// MAC-21: one executable, so macOS lists one program (WatchUnlock) for
/// Accessibility, Bluetooth and the keychain.
/// - `WatchUnlock --agent`: the LaunchAgent (watch link, card, typing, XPC,
///   and the unlock toast while no window process runs). LaunchServices
///   registers it as WatchUnlock, so it answers "open" by showing or starting
///   the window process (`AgentAppDelegate`).
/// - anything else: the app (setup, settings, menu bar, card commands).
@main
enum AppEntry {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--agent") {
            AgentMain.run(arguments: args)
        }
        WatchUnlockApp.main()
    }
}
