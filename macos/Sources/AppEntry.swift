import AppKit

/// MAC-21: one executable, so macOS lists one program (WatchUnlock) for
/// Accessibility, Bluetooth and the keychain.
/// - `WatchUnlock --agent`: the LaunchAgent (watch link, card, typing, XPC).
///   It stays out of LaunchServices and never runs an AppKit app (MAC-23).
/// - `WatchUnlock --toast`: shows the unlock toast for the agent while the
///   window process isn't running (UNLOCK-9), then quits.
/// - anything else: the app (setup, settings, menu bar, card commands).
@main
enum AppEntry {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--agent") {
            AgentMain.run(arguments: args)
        }
        if args.contains("--toast") {
            MainActor.assumeIsolated {
                let app = NSApplication.shared
                app.setActivationPolicy(.accessory)
                UnlockToastController.shared.show(watchName: WatchName.load() ?? "Watch")
                Task { @MainActor in
                    // The toast fades out after 3 s (UNLOCK-9).
                    try? await Task.sleep(for: .seconds(4))
                    exit(0)
                }
                app.run()
            }
            exit(0)
        }
        WatchUnlockApp.main()
    }
}
