import Foundation
import AppKit
import os

// The agent — a LaunchAgent that owns the BLE watch link and serves an
// NSXPC Mach service to the token extension, the host app and AgentProbe.
// It also contains the watch-gated "press a key to unlock" typing logic
// (LockWatcher), replacing Helper/pinhelper.
//
// Usage:
//   WatchUnlockAgent [--no-typing]     launchd mode (XPC service + LockWatcher). Runs
//                                      only under its launchd job (MAC-18).
//                                      --no-typing hard-disables typing even if
//                                      agent-typing.txt says "on".
//   WatchUnlockAgent --pair            pair with the watch (6-digit code)
//   WatchUnlockAgent --unpair          forget the session key (keychain item)
//   WatchUnlockAgent --auth-test       transport-auth checks (replay, stale, bad MAC, unauth)
//   WatchUnlockAgent --latency [N]     authenticated round trips + reconnect timing
//   WatchUnlockAgent --approve-test    one approve request (no typing)
//   WatchUnlockAgent --status          paired? + authenticated ping
//   WatchUnlockAgent --ble-measure     legacy unauthenticated R3 measurement
//   WatchUnlockAgent --rssi-calibrate [S] sample S s at the keyboard, save the per-pair RSSI threshold
//   WatchUnlockAgent --rssi-probe [S]  sample the watch RSSI for S seconds (distance calibration)

/// MAC-21: the agent's entry. The app runs it as `WatchUnlock --agent` (its
/// LaunchAgent), so macOS lists one program, WatchUnlock; the standalone dev
/// agent (`smartcard-poc/Agent`) runs it from its own `main.swift`.
enum AgentMain {
    static func run(arguments: [String]) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        leaveLaunchServices()
        let args = arguments
        let macName = Host.current().localizedName ?? "Mac"

        func intArg(_ name: String, _ def: Int) -> Int {
            guard let i = args.firstIndex(of: name), i + 1 < args.count, let v = Int(args[i + 1]) else { return def }
            return v
        }

        if args.contains("--ble-measure") {
            let rounds = intArg("--rounds", 50)
            print("WatchUnlockAgent --ble-measure rounds=\(rounds)") // log-ok: dev CLI result printed to the maintainer's terminal; no key material or names
            BleMeasure.run(rounds: rounds)
            exit(0)
        }
        if args.contains("--pair") {
            let r = Pairing.run(macName: macName)
            if r == 0 { _ = RssiCalibration.run(seconds: 8) }
            exit(r)
        }
        if args.contains("--rssi-calibrate") {
            exit(RssiCalibration.run(seconds: intArg("--rssi-calibrate", 8)))
        }
        if args.contains("--unpair") {
            WatchSessionKey.delete()
            print("Session key deleted from the keychain.")
            exit(0)
        }
        if args.contains("--auth-test") {
            let link = WatchRemoteSigner()
            print("auth-test against the watch (expect: 1 OK, 10 OK, all others ERROR auth:…)")
            for line in link.authSelfTest() { print("  " + line) }
            link.disconnect()
            exit(0)
        }
        if args.contains("--latency") {
            LatencyMeasure.run(rounds: intArg("--latency", 50))
            exit(0)
        }
        if args.contains("--status") {
            // Exit 0 = paired and the watch answers an authenticated ping; 2 = not paired; 1 = unreachable/error.
            guard WatchSessionKey.load() != nil else { print("STATUS not-paired"); exit(2) }
            let link = WatchRemoteSigner()
            let t0 = Date()
            do { try link.ping(); print("STATUS paired, authenticated ping OK (\(Int(Date().timeIntervalSince(t0) * 1000)) ms incl. connect)"); link.disconnect(); exit(0) }
            catch { print("STATUS paired, ping FAILED: \(error)"); link.disconnect(); exit(1) } // log-ok: dev CLI result printed to the maintainer's terminal; no key material or names
        }
        if args.contains("--rssi-probe") {
            // Continuous Mac-side RSSI sampling of the paired watch, for distance calibration.
            // Prints one line per sample: epoch-ms <tab> dBm, and a summary every second on stderr.
            let secs = intArg("--rssi-probe", 600)
            let link = WatchRemoteSigner()
            _ = link.connectNow()
            let end = Date().addingTimeInterval(TimeInterval(secs))
            var window: [Int] = []
            var lastSummary = Date()
            while Date() < end {
                if let r = link.readRSSIOnce() {
                    print("\(Int(Date().timeIntervalSince1970 * 1000))\t\(r)") // log-ok: dev CLI result printed to the maintainer's terminal; no key material or names
                    window.append(r)
                } else {
                    print("\(Int(Date().timeIntervalSince1970 * 1000))\tNA")
                    usleep(300_000)
                }
                if Date().timeIntervalSince(lastSummary) >= 1, !window.isEmpty {
                    let s = window.sorted()
                    FileHandle.standardError.write("n=\(s.count) med=\(s[s.count / 2]) min=\(s.first!) max=\(s.last!)\n".data(using: .utf8)!)
                    window.removeAll(); lastSummary = Date()
                }
                usleep(50_000)
            }
            link.disconnect()
            exit(0)
        }
        if args.contains("--approve-test") {
            let link = WatchRemoteSigner()
            let t0 = Date()
            do { try link.approve(macName: macName); print("APPROVED in \(Int(Date().timeIntervalSince(t0) * 1000)) ms") }
            catch { print("NOT APPROVED after \(Int(Date().timeIntervalSince(t0) * 1000)) ms: \(error)") } // log-ok: dev CLI result printed to the maintainer's terminal; no key material or names
            link.disconnect()
            exit(0)
        }

        // MAC-18: a copy not started by our launchd job opens the app and quits, so it
        // never races the real agent for the watch, the card or the keyboard.
        guard AgentLaunchPolicy.shouldServe(environment: ProcessInfo.processInfo.environment) else {
            print("WatchUnlockAgent runs only as its LaunchAgent; opening WatchUnlock instead.")
            // The app's own executable (MAC-21) opens its own bundle; the standalone
            // dev agent has none to open.
            let hostApp = Bundle.main.bundleURL
            // `open` rather than NSWorkspace: NSWorkspace.open blocked here and the copy never quit.
            if Bundle.main.bundleIdentifier == TokenConstants.macAppBundleID, AgentLaunchPolicy.shouldOpenApp(environment: ProcessInfo.processInfo.environment) {
                let opener = Process()
                opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                opener.arguments = [hostApp.path]
                try? opener.run()
            }
            exit(0)
        }

        let serviceName = TokenConstants.agentMachServiceName

        let agent = AgentXPC()
        let lockWatcher = LockWatcher(link: agent.watchLink, hardDisabled: args.contains("--no-typing"), macName: macName)
        agent.onWatchSigned = { [weak lockWatcher] in lockWatcher?.watchSigned() }
        let listener = NSXPCListener(machServiceName: serviceName)
        listener.delegate = agent
        listener.resume()

        lockWatcher.start()

        // Repair the token registration if ctkd dropped it while it should be active.
        RegistrationRepair.check(reason: "agent start")

        // MAC-12: an update replaces this executable under the running agent, and the
        // old process can no longer be validated (the token refuses it; Accessibility
        // can't be granted to it). Quit when the file changes; launchd starts the new one.
        let ownExecutable = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let startedWith = AgentLaunchPolicy.executableIdentity(atPath: ownExecutable)
        let replacedCheck = Timer(timeInterval: 5, repeats: true) { _ in
            guard AgentLaunchPolicy.agentBinaryReplaced(
                startedWith: startedWith, now: AgentLaunchPolicy.executableIdentity(atPath: ownExecutable)) else { return }
            Logger(subsystem: "io.github.marcoslor.watchunlock.agent", category: "lock")
                .info("agent:binary-replaced exiting")
            exit(0)
        }
        RunLoop.main.add(replacedCheck, forMode: .common)

        print("WatchUnlockAgent listening pid=\(getpid())") // log-ok: process id only
        // A run loop (not dispatchMain) so distributed notifications and timers fire.
        // MAC-23: never an AppKit app loop: bluetoothd scans for a daemon, but gives
        // an app in the background no advertisements, so it would never find the
        // watch (R-AGENT-1).
        RunLoop.main.run()
        fatalError("RunLoop.main.run() returned") // unrecoverable: RunLoop.main.run() never returns; reaching here means the run loop is gone
    }

    /// MAC-23: the agent is the app's own executable (MAC-21). Once anything in
    /// it talked to LaunchServices, LaunchServices took it for the running
    /// WatchUnlock and sent it the "open" of a double-click, which it can't
    /// answer (-600, no window). Opting out before any of that, as Chromium's
    /// helper processes do, keeps "open" starting the real app. The agent then
    /// can't list running apps; it uses `WindowProcessPresence` instead.
    private static func leaveLaunchServices() {
        typealias SetConnectionStatus = @convention(c) (UInt64, UnsafeMutableRawPointer?) -> Void
        let doNotConnectToServer: UInt64 = 0x1
        guard let coreServices = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY),
              let symbol = dlsym(coreServices, "_LSSetApplicationLaunchServicesServerConnectionStatus") else {
            Logger(subsystem: "io.github.marcoslor.watchunlock.agent", category: "lock")
                .error("agent:launchservices-optout unavailable")
            return
        }
        unsafeBitCast(symbol, to: SetConnectionStatus.self)(doNotConnectToServer, nil)
    }
}
