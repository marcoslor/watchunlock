import Foundation
import AppKit
import ApplicationServices
import CryptoKit
import Security
import ServiceManagement
import os

private let log = Logger(subsystem: TokenConstants.macAppBundleID, category: "system")

enum AdminCommandResult: Equatable {
    case success
    case cancelled
    case failed(String)
}

/// Bridges WatchUnlock.app with macOS services: SMAppService, token registration,
/// sc_auth pairing, System Settings deep links, and Accessibility checks.
enum SystemBridge {
    static let loginKeyHashFileName = "login-key-hash.txt"

    static func loginKeyHashURL() throws -> URL {
        try KeyStore.storageDirectory().appendingPathComponent(loginKeyHashFileName)
    }

    static func savedLoginKeyHash() -> String? {
        guard let url = try? loginKeyHashURL(),
              let s = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    static func saveLoginKeyHash(_ hex: String) {
        guard let url = try? loginKeyHashURL() else { return }
        try? "\(hex.uppercased())\n".write(to: url, atomically: true, encoding: .utf8)
    }

    static func clearLoginKeyHash() {
        guard let url = try? loginKeyHashURL() else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Key-1's hash for `sc_auth` (PAIR-11): the saved one, or else the SHA-1 of
    /// the public key in the saved login certificate, so Remove Watch and
    /// Reset can still unpair when `login-key-hash.txt` is gone (MAC-17).
    static func loginKeyHash() -> String? {
        if let saved = savedLoginKeyHash() { return saved }
        guard let url = try? KeyStore.watchCertURL(),
              let der = try? Data(contentsOf: url),
              let cert = SecCertificateCreateWithData(nil, der as CFData),
              let key = SecCertificateCopyKey(cert),
              let x963 = SecKeyCopyExternalRepresentation(key, nil) as Data? else { return nil }
        return sha1Hex(x963)
    }

    // MARK: - The card at rest (UNLOCK-26, MAC-16)

    /// The watch's login and wrap certificates are on disk, so the agent can add
    /// the card for an approved attempt.
    static func hasSavedCertificates() -> Bool {
        guard let login = try? KeyStore.watchCertURL(), let wrap = try? KeyStore.watchWrapCertURL() else { return false }
        return FileManager.default.fileExists(atPath: login.path) && FileManager.default.fileExists(atPath: wrap.path)
    }

    static func deleteSavedCertificates() {
        for url in [try? KeyStore.watchCertURL(), try? KeyStore.watchWrapCertURL()].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Unregisters the card and records desired = inactive, so the agent's
    /// repair-on-lock never adds it back (UNLOCK-26). Leaves `sc_auth` alone.
    static func removeCard() {
        KeyStore.setDesired(active: false)
        if TokenRegistrar.isRegistered() {
            TokenRegistrar.remove()
            log.info("card:removed")
        }
    }

    /// The login window's lock is up. The app never touches the card then: an
    /// attempt may be using it (UNLOCK-26).
    static func isScreenLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    // MARK: - SMAppService & LaunchAgent fallback (Agent + Open at Login)

    private static let agentLaunchdLabel = "io.github.marcoslor.watchunlock.agent"

    private static func fallbackLaunchAgentPlistURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(agentLaunchdLabel).plist")
    }

    static func isAgentLoadedInLaunchd() -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: TokenConstants.launchctlExecutablePath)
        proc.arguments = ["print", "gui/\(getuid())/\(agentLaunchdLabel)"]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// MAC-13: a build without a Team ID runs the agent as a plain user LaunchAgent,
    /// because with SIP on launchd refuses its SMAppService job. Idempotent: it
    /// drops any SMAppService registration and (re)loads the plist only when it
    /// changed or the job isn't running.
    static func installUserLaunchAgent() {
        let svc = SMAppService.agent(plistName: TokenConstants.agentPlistName)
        let target = "gui/\(getuid())/\(AgentLaunchPolicy.label)"
        let plistURL = AgentLaunchPolicy.userLaunchAgentURL()
        if AgentLaunchPolicy.shouldDropSMAppService(
            registered: svc.status == .enabled || svc.status == .requiresApproval,
            launchctlPrint: launchctl(["print", target]).output,
            plistPath: plistURL.path,
        ) {
            do {
                try svc.unregister()
                log.info("agent: dropped SMAppService registration (no Team ID)")
            } catch {
                log.warning("agent SMAppService unregister error code=\((error as NSError).code, privacy: .public)")
            }
        }
        // MAC-20: never point the agent's job at a translocated copy, and use one
        // spelling of the path so /var and /private/var don't rewrite the job.
        guard !AgentLaunchPolicy.isTranslocated(bundlePath: Bundle.main.bundlePath) else {
            log.error("agent: not installed from a translocated copy")
            return
        }
        // MAC-21: the agent is this app's own executable, run with --agent.
        guard let ownExec = Bundle.main.executablePath else { return }
        let exec = AgentLaunchPolicy.canonicalPath(ownExec)
        guard FileManager.default.isExecutableFile(atPath: exec) else { return }
        let wanted = AgentLaunchPolicy.userLaunchAgentPlist(agentExecutable: exec) as NSDictionary
        let existing = (try? Data(contentsOf: plistURL))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) } as? NSDictionary
        if existing == wanted,
           AgentLaunchPolicy.isUserAgentRunning(launchctlPrint: launchctl(["print", target]).output,
                                                plistPath: plistURL.path) {
            return
        }
        try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        guard let data = try? PropertyListSerialization.data(fromPropertyList: wanted, format: .xml, options: 0),
              (try? data.write(to: plistURL, options: .atomic)) != nil else {
            log.error("agent: user LaunchAgent plist write failed")
            return
        }
        _ = launchctl(["bootout", target])
        let status = launchctl(["bootstrap", "gui/\(getuid())", plistURL.path]).status
        log.info("agent: user LaunchAgent bootstrapped status=\(status, privacy: .public)")
    }

    private static func launchctl(_ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return (-1, "") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    static func registerAgentService() {
        if AgentLaunchPolicy.method(teamID: AgentLaunchPolicy.teamID(of: Bundle.main.bundleURL)) == .userLaunchAgent {
            installUserLaunchAgent()
            return
        }
        let svc = SMAppService.agent(plistName: TokenConstants.agentPlistName)
        do {
            try svc.register()
            log.info("registered agent SMAppService status=\(svc.status.rawValue, privacy: .public)")
        } catch {
            let errCode = (error as NSError).code
            log.warning("agent SMAppService register error code=\(errCode, privacy: .public)")
        }

        // Fallback for local self-signed builds without a Team ID where SMAppService does not load the job.
        if !isAgentLoadedInLaunchd() {
            guard let agentExec = Bundle.main.executablePath, // MAC-21: the app's own executable
                  FileManager.default.isExecutableFile(atPath: agentExec) else { return }
            let plistURL = fallbackLaunchAgentPlistURL()
            try? FileManager.default.createDirectory(
                at: plistURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
            )
            let dict: [String: Any] = [
                "Label": agentLaunchdLabel,
                "ProgramArguments": [agentExec, "--agent"],
                "MachServices": [TokenConstants.agentMachServiceName: true],
                "RunAtLoad": true,
                "KeepAlive": true,
                "ProcessType": "Interactive",
                "LimitLoadToSessionType": "Aqua",
            ]
            if let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) {
                try? data.write(to: plistURL, options: .atomic)
                let boot = Process()
                boot.executableURL = URL(fileURLWithPath: TokenConstants.launchctlExecutablePath)
                boot.arguments = ["bootstrap", "gui/\(getuid())", plistURL.path]
                boot.standardOutput = Pipe()
                boot.standardError = Pipe()
                try? boot.run()
                boot.waitUntilExit()
                log.info("bootstrapped fallback LaunchAgent status=\(boot.terminationStatus, privacy: .public)")
            }
        }
    }

    static func unregisterAgentService() {
        let svc = SMAppService.agent(plistName: TokenConstants.agentPlistName)
        do {
            try svc.unregister()
            log.info("unregistered agent SMAppService")
        } catch {
            let errCode = (error as NSError).code
            log.warning("agent SMAppService unregister error code=\(errCode, privacy: .public)")
        }

        let bootout = Process()
        bootout.executableURL = URL(fileURLWithPath: TokenConstants.launchctlExecutablePath)
        bootout.arguments = ["bootout", "gui/\(getuid())/\(agentLaunchdLabel)"]
        bootout.standardOutput = Pipe()
        bootout.standardError = Pipe()
        try? bootout.run()
        bootout.waitUntilExit()

        let plistURL = fallbackLaunchAgentPlistURL()
        if FileManager.default.fileExists(atPath: plistURL.path) {
            try? FileManager.default.removeItem(at: plistURL)
        }
    }

    static func waitForAgentAlive(timeout: TimeInterval = 5.0) -> Bool {
        guard let dir = try? KeyStore.storageDirectory() else { return false }
        let pongURL = dir.appendingPathComponent("agent-pong.txt")
        try? FileManager.default.removeItem(at: pongURL)
        let deadline = Date().addingTimeInterval(timeout)
        var nextPing = Date.distantPast
        while Date() < deadline {
            if Date() >= nextPing {
                notifyAgent("pingAgent")
                nextPing = Date().addingTimeInterval(0.4)
            }
            if FileManager.default.fileExists(atPath: pongURL.path) {
                try? FileManager.default.removeItem(at: pongURL)
                return true
            }
            usleep(80_000)
        }
        return false
    }

    static func isAgentRequiresApproval() -> Bool {
        SMAppService.agent(plistName: TokenConstants.agentPlistName).status == .requiresApproval
    }

    static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    static func isOpenAtLoginEnabled() -> Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setOpenAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            let errCode = (error as NSError).code
            log.warning("mainApp SMAppService toggle failed code=\(errCode, privacy: .public)")
        }
    }

    // MARK: - System Settings deep links

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openBluetoothSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Watch certificates via Agent (PAIR-9, PAIR-11)

    /// Starts WatchUnlockAgent if needed, asks it to get one watch approval +
    /// sign both certificates on its persistent BLE link (keeping the approval
    /// window open for `ctkbind`'s `signData` during `sc_auth pair`), and returns
    /// key-1's SHA-1 public key hash (PAIR-11). It leaves the card out: the admin
    /// shell adds it only for `sc_auth pair` (MAC-16, UNLOCK-26).
    /// - Parameter onWatchReached: called once, off the main thread, when the
    ///   agent has reached the watch and asked it to approve (PAIR-15).
    static func prepareCertificatesWithWatchApproval(onWatchReached: @escaping @Sendable () -> Void = {}) throws -> String {
        let dir = try KeyStore.storageDirectory()
        registerAgentService()
        guard waitForAgentAlive(timeout: 6.0) else {
            throw NSError(
                domain: "WatchUnlock",
                code: -10,
                userInfo: [NSLocalizedDescriptionKey: "Background helper could not start. Check Login Items in System Settings."],
            )
        }

        let statusURL = dir.appendingPathComponent("card-prep-status.txt")
        let phaseURL = dir.appendingPathComponent(TokenConstants.cardPrepPhaseFileName)
        try? FileManager.default.removeItem(at: statusURL)
        try? FileManager.default.removeItem(at: phaseURL)
        notifyAgent("prepareCardCerts")

        var deadline = Date().addingTimeInterval(25.0)
        var reached = false
        var statusLine: String?
        while Date() < deadline {
            if !reached, (try? String(contentsOf: phaseURL, encoding: .utf8))?.hasPrefix("reached") == true {
                reached = true
                // The person now has the request on their wrist: give them time to approve.
                deadline = Date().addingTimeInterval(30.0)
                onWatchReached()
            }
            if let s = try? String(contentsOf: statusURL, encoding: .utf8) {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    statusLine = trimmed
                    break
                }
            }
            usleep(100_000)
        }
        try? FileManager.default.removeItem(at: statusURL)

        guard let statusLine else {
            throw WatchRemoteSigner.LinkError.transport("timeout")
        }
        if statusLine.hasPrefix("err:") {
            let reason = String(statusLine.dropFirst(4))
            if reason == "transport" {
                throw WatchRemoteSigner.LinkError.transport("watch unreachable")
            }
            throw WatchRemoteSigner.LinkError.rejected(reason)
        }
        guard statusLine.hasPrefix("ok:") else {
            throw WatchRemoteSigner.LinkError.badReply("unexpected status")
        }
        let key1HashHex = String(statusLine.dropFirst(3)).uppercased()
        guard hasSavedCertificates() else {
            throw WatchRemoteSigner.LinkError.badReply("certificates missing")
        }
        if let exe = Bundle.main.executablePath, !AgentLaunchPolicy.isTranslocated(bundlePath: exe) {
            try? exe.write(to: try KeyStore.appPathURL(), atomically: true, encoding: .utf8)
        }
        saveLoginKeyHash(key1HashHex)
        return key1HashHex
    }

    /// Invoked right before `sc_auth pair` (after the admin password prompt) so if
    /// typing the password took >10 s, WatchUnlockAgent refreshes its watch approval window.
    static func ensureAgentApprovalFresh(timeout: TimeInterval = 12.0) -> Bool {
        guard let dir = try? KeyStore.storageDirectory() else { return false }
        let statusURL = dir.appendingPathComponent("approval-fresh-status.txt")
        try? FileManager.default.removeItem(at: statusURL)
        notifyAgent("ensureApprovalFresh")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let s = try? String(contentsOf: statusURL, encoding: .utf8) {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    try? FileManager.default.removeItem(at: statusURL)
                    return trimmed == "ok"
                }
            }
            usleep(80_000)
        }
        return false
    }

    static func ensureRegisteredFromSavedCerts() -> Bool {
        guard KeyStore.desiredActive() else { return true }
        if TokenRegistrar.isRegistered() { return true }
        do {
            let login = try Data(contentsOf: try KeyStore.watchCertURL())
            let wrap = try Data(contentsOf: try KeyStore.watchWrapCertURL())
            try TokenRegistrar.register(certificateDER: login, wrapCertificateDER: wrap, useWatch: true)
            KeyStore.setDesired(active: true)
            if let exe = Bundle.main.executablePath, !AgentLaunchPolicy.isTranslocated(bundlePath: exe) {
                try? exe.write(to: try KeyStore.appPathURL(), atomically: true, encoding: .utf8)
            }
            return true
        } catch {
            let errCode = (error as NSError).code
            log.error("re-register from saved certs failed code=\(errCode, privacy: .public)")
            return false
        }
    }

    /// Non-destructive live CryptoTokenKit + WatchUnlockToken.appex + XPC + WatchUnlockAgent
    /// round-trip check used by `--self-test-ctk`. Exercises the exact `signData` path
    /// that `ctkbind` (`sc_auth pair`) and `loginwindow` invoke.
    static func selfTestCtkRegistration() -> Bool {
        if KeyStore.desiredActive() || TokenRegistrar.isRegistered() {
            return true
        }
        guard let dir = try? KeyStore.storageDirectory() else { return false }
        let modeURL = dir.appendingPathComponent(TokenConstants.agentModeFileName)
        let previousMode = try? String(contentsOf: modeURL, encoding: .utf8)
        let agentWasLoaded = isAgentLoadedInLaunchd()

        registerAgentService()
        guard waitForAgentAlive(timeout: 6.0) else {
            if !agentWasLoaded { unregisterAgentService() }
            return false
        }

        let ephLogin = P256.Signing.PrivateKey()
        let ephWrap = P256.Signing.PrivateKey()
        let subject = CertBuilder.name(commonName: "WatchUnlock SelfTest", organization: "WatchUnlock", organizationalUnit: "SelfTest")
        let now = Date()
        let loginTBS = CertBuilder.tbsCertificate(
            subject: subject,
            publicKeyData: ephLogin.publicKey.x963Representation,
            serial: 42,
            notBefore: now.addingTimeInterval(-60),
            notAfter: now.addingTimeInterval(3600),
            keyUsage: 0x80,
        )
        guard let loginSig = try? ephLogin.signature(for: loginTBS).derRepresentation else { return false }
        let loginCert = CertBuilder.assemble(tbs: loginTBS, signature: loginSig)

        let wrapTBS = CertBuilder.tbsCertificate(
            subject: subject,
            publicKeyData: ephWrap.publicKey.x963Representation,
            serial: 43,
            notBefore: now.addingTimeInterval(-60),
            notAfter: now.addingTimeInterval(3600),
            keyUsage: 0x08,
            issuer: subject,
        )
        guard let wrapSig = try? ephLogin.signature(for: wrapTBS).derRepresentation else { return false }
        let wrapCert = CertBuilder.assemble(tbs: wrapTBS, signature: wrapSig)

        defer {
            TokenRegistrar.remove()
            _ = KeyStore.purgeLocalPrivateKeys()
            if let previousMode {
                try? previousMode.write(to: modeURL, atomically: true, encoding: .utf8)
            } else {
                try? FileManager.default.removeItem(at: modeURL)
            }
            if !agentWasLoaded {
                unregisterAgentService()
            }
        }

        do {
            try "local".write(to: modeURL, atomically: true, encoding: .utf8)
            try ephLogin.x963Representation.write(to: try KeyStore.privateKeyURL(), options: .atomic)
            try ephWrap.x963Representation.write(to: try KeyStore.wrapKeyURL(), options: .atomic)
            try TokenRegistrar.register(certificateDER: loginCert, wrapCertificateDER: wrapCert, useAgent: true)

            let expectedHash = Data(Insecure.SHA1.hash(data: ephLogin.publicKey.x963Representation))
            let fullTokenID = "\(TokenConstants.classID):\(TokenConstants.instanceID)"
            let query: [String: Any] = [
                kSecClass as String: kSecClassKey,
                kSecReturnRef as String: true,
                kSecReturnAttributes as String: true,
                kSecMatchLimit as String: kSecMatchLimitAll,
            ]
            // ctkd spawns WatchUnlockToken asynchronously on first configuration write (~100-300 ms).
            var matchedKey: SecKey?
            var matchedHash = false
            let lookupDeadline = Date().addingTimeInterval(4.0)
            while Date() < lookupDeadline {
                var out: CFTypeRef?
                if SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
                   let items = out as? [[String: Any]] {
                    for entry in items where (entry[kSecAttrTokenID as String] as? String) == fullTokenID {
                        if (entry[kSecAttrLabel as String] as? String) == "WatchUnlock Auth Key",
                           let ref = entry[kSecValueRef as String] {
                            matchedKey = (ref as! SecKey) // unrecoverable: kSecClassKey kSecValueRef is SecKey
                            matchedHash = (entry[kSecAttrApplicationLabel as String] as? Data) == expectedHash
                            break
                        }
                    }
                }
                if matchedKey != nil { break }
                usleep(120_000)
            }
            guard let secKey = matchedKey, matchedHash else {
                log.error("selfTest lookup failed foundKey=\(matchedKey != nil, privacy: .public) matchedHash=\(matchedHash, privacy: .public)") // log-ok: boolean self-test key/hash presence, no key material
                return false
            }
            let challenge = Data("watchunlock-ctk-xpc-selftest".utf8)
            var signErr: Unmanaged<CFError>?
            guard let sigData = SecKeyCreateSignature(
                secKey,
                .ecdsaSignatureMessageX962SHA256,
                challenge as CFData,
                &signErr,
            ) as Data? else {
                let code = (signErr?.takeRetainedValue() as Error? as NSError?)?.code ?? -1
                log.error("selfTest sign failed code=\(code, privacy: .public)")
                return false
            }
            guard let parsedSig = try? P256.Signing.ECDSASignature(derRepresentation: sigData) else {
                log.error("selfTest der parse failed")
                return false
            }
            return TokenRegistrar.isRegistered() && ephLogin.publicKey.isValidSignature(parsedSig, for: challenge)
        } catch {
            let code = (error as NSError).code
            log.error("selfTest register failed code=\(code, privacy: .public)")
            return false
        }
    }

    private static func verifyECDSA(message: Data, signature: Data, publicKey: Data) -> Bool {
        guard let k = try? P256.Signing.PublicKey(x963Representation: publicKey),
              let sig = try? P256.Signing.ECDSASignature(derRepresentation: signature) else { return false }
        return k.isValidSignature(sig, for: message)
    }

    static func sha1Hex(_ data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02X", $0) }.joined()
    }

    // MARK: - sc_auth (admin prompt for pair / unpair, read-only list)

    static func isValidHexHash(_ hash: String) -> Bool {
        hash.count == 40 && hash.allSatisfy { $0.isHexDigit }
    }

    /// Read-only check via `sc_auth list` for MAC-7 Needs attention.
    static func isScAuthPaired(hashHex: String) -> Bool {
        guard isValidHexHash(hashHex) else { return false }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: TokenConstants.scAuthExecutablePath)
        proc.arguments = ["list", "-u", NSUserName()] // auth-read: check whether our login key hash is paired
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return true // don't falsely alarm if sc_auth couldn't run
        }
        guard proc.terminationStatus == 0 else { return true }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return out.uppercased().contains(hashHex.uppercased())
    }

    static func runScAuthPair(hashHex: String) -> AdminCommandResult {
        runScAuthAdmin(verb: "pair", hashHex: hashHex)
    }

    static func runScAuthUnpair(hashHex: String) -> AdminCommandResult {
        runScAuthAdmin(verb: "unpair", hashHex: hashHex)
    }

    private static func runScAuthAdmin(verb: String, hashHex: String) -> AdminCommandResult {
        guard verb == "pair" || verb == "unpair", isValidHexHash(hashHex) else {
            return .failed("Invalid login key hash.")
        }
        let user = NSUserName()
        // Reject unexpected characters in username before embedding in shell command.
        guard !user.isEmpty, user.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == ".") }) else {
            return .failed("Unsupported user account name.")
        }
        let cmd = TokenConstants.scAuthAdminShellCommand(
            verb: verb,
            user: user,
            uid: getuid(),
            hashHex: hashHex,
            preApproveExecutablePath: verb == "pair" ? Bundle.main.executablePath : nil,
        )
        // MAC-16: every admin prompt this app opens takes the password, which
        // macOS refuses while our card is registered. The machines remove the
        // card first; this is the last guard before the prompt.
        removeCard()
        defer { removeCard() }
        let escaped = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escaped)\" with administrator privileges"
        var errInfo: NSDictionary?
        guard let script = NSAppleScript(source: source) else {
            return .failed("Could not create admin prompt.")
        }
        _ = script.executeAndReturnError(&errInfo)
        if let errInfo {
            let code = errInfo[NSAppleScript.errorNumber] as? Int ?? -1
            if code == -128 {
                return .cancelled
            }
            return .failed("macOS could not update the login link (error \(code)).")
        }
        return .success
    }

    // MARK: - Agent commands

    static func notifyAgent(_ command: String) {
        DistributedNotificationCenter.default().postNotificationName(
            TokenConstants.agentCommandNotification,
            object: command,
            userInfo: nil,
            deliverImmediately: true,
        )
    }
}
