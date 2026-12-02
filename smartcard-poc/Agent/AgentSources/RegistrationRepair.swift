import Foundation
import os

/// Re-registers the token if ctkd dropped its configuration while the user
/// wants it active.
///
/// The host app records the desired state in `<app group>/token-desired.txt`
/// ("active" after `--keys-from-watch`, "inactive" after `--deactivate`) plus
/// its own executable path in `app-path.txt`. The Agent can't call
/// `TKTokenDriver.Configuration` itself (that API only sees drivers inside the
/// calling app's bundle), so it checks ctkd's per-user store
/// (`com.apple.security.ctkd-db` → `tokens`) and, if our instance is missing,
/// runs `SmartCardPoc --ensure-registered`, which re-registers from the saved
/// public certificates (no BLE, no private keys).
enum RegistrationRepair {
    private static let log = Logger(subsystem: "io.github.marcoslor.watchunlock.agent", category: "repair")
    static let tokenKey = "\(TokenConstants.classID):\(TokenConstants.instanceID)"

    static func desiredActive() -> Bool {
        guard let dir = try? KeyStore.storageDirectory(),
              let s = try? String(contentsOf: dir.appendingPathComponent("token-desired.txt"), encoding: .utf8) else { return false }
        return s.trimmingCharacters(in: .whitespacesAndNewlines) == "active"
    }

    static func configPresent() -> Bool {
        let tokens = CFPreferencesCopyAppValue("tokens" as CFString, "com.apple.security.ctkd-db" as CFString) as? [String: Any]
        return tokens?[tokenKey] != nil
    }

    static func check(reason: String) {
        CFPreferencesAppSynchronize("com.apple.security.ctkd-db" as CFString)
        guard desiredActive() else { return }
        if configPresent() { log.info("repair(\(reason, privacy: .public)): token config present"); return }
        guard let dir = try? KeyStore.storageDirectory(),
              let app = try? String(contentsOf: dir.appendingPathComponent("app-path.txt"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
              FileManager.default.isExecutableFile(atPath: app) else {
            log.error("repair(\(reason, privacy: .public)): config missing but app path unknown"); return
        }
        log.warning("repair(\(reason, privacy: .public)): token config MISSING while desired=active -> re-registering")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: app)
        p.arguments = ["--ensure-registered"]
        do { try p.run(); p.waitUntilExit() } catch {
            log.error("repair: launch failed \(String(describing: error), privacy: .public)"); return
        }
        CFPreferencesAppSynchronize("com.apple.security.ctkd-db" as CFString)
        log.info("repair: exit=\(p.terminationStatus, privacy: .public) present=\(configPresent(), privacy: .public)")
    }
}
