import AppKit
import os

/// MAC-21: the agent is the app's own executable, so LaunchServices registers it
/// as "WatchUnlock" and sends it the "open" a double-click, Spotlight or the Dock
/// makes. Without an `NSApplication` event loop that Apple event went unanswered
/// (`open` failed with -600) and no window appeared. The agent answers it by
/// showing the window process's window, or by starting the window process.
final class AgentAppDelegate: NSObject, NSApplicationDelegate {
    private let log = Logger(subsystem: "io.github.marcoslor.watchunlock.agent", category: "lock")

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openWindowProcess()
        return false
    }

    /// Quitting the agent from outside (an AppleScript `quit` aimed at WatchUnlock)
    /// would only make launchd start it again; logout and shutdown still end it.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let reason = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: kAEQuitReason)?.typeCodeValue
        let endsSession = reason == kAELogOut || reason == kAEReallyLogOut
            || reason == kAEShowRestartDialog || reason == kAEShowShutdownDialog
            || reason == kAERestart || reason == kAEShutDown
        return endsSession ? .terminateNow : .terminateCancel
    }

    private func openWindowProcess() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: TokenConstants.macAppBundleID)
        let action = AgentLaunchPolicy.reopenAction(
            ownPID: getpid(),
            instances: running.map { (pid: $0.processIdentifier, finishedLaunching: $0.isFinishedLaunching) })
        switch action {
        case .showWindow(let pid):
            log.info("agent:reopen action=show-window")
            if #available(macOS 14.0, *), let window = running.first(where: { $0.processIdentifier == pid }) {
                NSApp.yieldActivation(to: window)
            }
            DistributedNotificationCenter.default().postNotificationName(
                TokenConstants.showWindowNotification, object: nil, userInfo: nil, deliverImmediately: true)
        case .launchWindowProcess:
            log.info("agent:reopen action=launch-window-process")
            // A new instance: without -n, LaunchServices would hand the open back to us.
            let opener = Process()
            opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            opener.arguments = ["-n", Bundle.main.bundleURL.path]
            do { try opener.run() } catch {
                log.error("agent:reopen open-failed")
            }
        }
    }
}
