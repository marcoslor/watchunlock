import SwiftUI

@main
struct SmartCardPocApp: App {
    @StateObject private var model = AppModel()

    init() {
        // Headless modes for scripted testing:
        //   SmartCardPoc --register   generate/load key, register token, print hash
        //   SmartCardPoc --remove     remove token config and stored key material
        //   SmartCardPoc --deactivate remove token config only (keys + pairing kept;
        //                             --register brings the same card back)
        let args = CommandLine.arguments
        if args.contains("--deactivate") {
            TokenRegistrar.remove()
            KeyStore.setDesired(active: false)
            print("Token deactivated (keys kept). Re-enable with --register.")
            exit(0)
        }
        if args.contains("--ensure-registered") {
            let m = MainActor.assumeIsolated { AppModel() }
            let ok = MainActor.assumeIsolated { () -> Bool in
                let r = m.ensureRegistered(); print(m.status); return r
            }
            exit(ok ? 0 : 1)
        }
        if args.contains("--is-registered") {
            print(TokenRegistrar.isRegistered() ? "REGISTERED" : "NOT_REGISTERED")
            exit(0)
        }
        if args.contains("--keys-from-watch") {
            let m = MainActor.assumeIsolated { AppModel() }
            MainActor.assumeIsolated {
                m.generateAndRegisterFromWatch()
                print(m.status)
                if !m.hexHash.isEmpty { print("HASH=\(m.hexHash)") }
            }
            print("USE_WATCH=true")
            exit(0)
        }
        if args.contains("--register") || args.contains("--remove") {
            var delayMs = 0
            if let i = args.firstIndex(of: "--delay-ms"), i + 1 < args.count {
                delayMs = Int(args[i + 1]) ?? 0
            }
            let useAgent = args.contains("--use-agent")
            if args.contains("--local-mode"), let dir = try? KeyStore.storageDirectory() {
                // Deliberate switch back to software keys on the Mac (R1-style tests).
                try? "local".write(to: dir.appendingPathComponent(TokenConstants.agentModeFileName), atomically: true, encoding: .utf8)
            }
            let m = MainActor.assumeIsolated { AppModel() }
            MainActor.assumeIsolated {
                if args.contains("--remove") { m.remove() } else { m.generateAndRegister(delayMs: delayMs, useAgent: useAgent) }
                print(m.status)
                if !m.hexHash.isEmpty { print("HASH=\(m.hexHash)") }
                if delayMs > 0 { print("DELAY_MS=\(delayMs)") }
                if useAgent { print("USE_AGENT=true") }
            }
            exit(0)
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .frame(minWidth: 620, minHeight: 460)
        }
    }
}
