import Foundation
import Security

enum KeyStoreError: Error {
    case failedToExportKey
    case failedToLoadKey
}

/// Storage for the private key, certificate and public key shared between the
/// host app (writer) and the token extension (reader).
///
/// POC simplification: this is a plain file in the user's home directory. It
/// is NOT encrypted at rest and is NOT how the final product will work — the
/// watch will hold the private key and `RemoteSigner` will forward operations
/// to it instead of reading a local file.
enum KeyStore {

    /// Returns the folder the app and the agent share (MAC-11):
    /// `~/Library/Application Support/WatchUnlock`.
    ///
    /// Not the app-group container. With SIP on, macOS lets a process into an
    /// app-group container only if its app-group entitlement is validated by a
    /// provisioning profile or a Team ID. Our builds are signed with a local
    /// certificate and have neither, so `containerURL(...)` still returns a
    /// path but the kernel denies every read and write in it.
    ///
    /// Only unsandboxed processes (the app, the agent, the tools) may call
    /// this. The sandboxed token extension reads nothing from disk; it gets
    /// everything from the agent over XPC.
    static func storageDirectory() throws -> URL {
        guard let pw = getpwuid(getuid()) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let home = URL(fileURLWithPath: String(cString: pw.pointee.pw_dir), isDirectory: true)
        let dir = home
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(TokenConstants.storageDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return dir
    }

    static func privateKeyURL() throws -> URL {
        try storageDirectory().appendingPathComponent("private-key.der")
    }

    static func certificateURL() throws -> URL {
        try storageDirectory().appendingPathComponent("certificate.der")
    }

    static func publicKeyURL() throws -> URL {
        try storageDirectory().appendingPathComponent("public-key.der")
    }

    // MARK: - Watch mode hygiene

    /// The agent's backend, from `agent-mode.txt` (UNLOCK-23).
    enum AgentMode: Equatable {
        /// Keys live on the watch.
        case watch
        /// Software keys on the Mac (spike only). Also what no file means.
        case local
        /// The file exists but can't be read, or says something else. The
        /// agent signs nothing in this mode: it must never fall back to local.
        case unreadable
    }

    static func agentMode(in dir: URL) -> AgentMode {
        let url = dir.appendingPathComponent(TokenConstants.agentModeFileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return .local }
        guard let s = try? String(contentsOf: url, encoding: .utf8) else { return .unreadable }
        switch s.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "watch": return .watch
        case "local": return .local
        default: return .unreadable
        }
    }

    static func agentMode() -> AgentMode {
        guard let dir = try? storageDirectory() else { return .unreadable }
        return agentMode(in: dir)
    }

    /// True when `agent-mode.txt` says "watch" (keys live on the watch).
    static func isWatchMode() -> Bool {
        agentMode() == .watch
    }

    /// Deletes any leftover software private keys (watch mode keeps none on the Mac).
    /// Returns the file names that were removed.
    @discardableResult
    static func purgeLocalPrivateKeys() -> [String] {
        var removed: [String] = []
        for url in [try? privateKeyURL(), try? wrapKeyURL()].compactMap({ $0 }) where FileManager.default.fileExists(atPath: url.path) {
            if (try? FileManager.default.removeItem(at: url)) != nil { removed.append(url.lastPathComponent) }
        }
        return removed
    }

    static func refuseInWatchMode() throws {
        if agentMode() != .local {
            throw NSError(domain: "KeyStore", code: -100, userInfo: [NSLocalizedDescriptionKey:
                "watch mode is active: refusing to write a software private key to the Mac. Use --register --local-mode to switch back to local keys deliberately."])
        }
    }

    static func save(privateKey: SecKey, certificateDER: Data, publicKeyData: Data) throws {
        try refuseInWatchMode()
        let dir = try storageDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var error: Unmanaged<CFError>?
        guard let keyData = SecKeyCopyExternalRepresentation(privateKey, &error) as Data? else {
            throw error?.takeRetainedValue() ?? KeyStoreError.failedToExportKey
        }
        try keyData.write(to: try privateKeyURL(), options: .atomic)
        try certificateDER.write(to: try certificateURL(), options: .atomic)
        try publicKeyData.write(to: try publicKeyURL(), options: .atomic)
    }

    /// Loads the RSA private key written by the host app.
    static func loadPrivateKey() throws -> SecKey {
        try privateKey(from: Data(contentsOf: try privateKeyURL()))
    }

    /// Rebuilds the P-256 private key from its X9.63 representation (04 || X || Y || D).
    static func privateKey(from data: Data) throws -> SecKey {
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(data as CFData, attrs as CFDictionary, &error) else {
            throw error?.takeRetainedValue() ?? KeyStoreError.failedToLoadKey
        }
        return key
    }

    static func loadCertificateData() throws -> Data {
        try Data(contentsOf: try certificateURL())
    }

    static func loadPublicKeyData() throws -> Data {
        try Data(contentsOf: try publicKeyURL())
    }

    /// True when a previously generated key/certificate is present on disk.
    static func hasStoredMaterial() -> Bool {
        guard let k = try? privateKeyURL(), let c = try? certificateURL(), let p = try? publicKeyURL() else {
            return false
        }
        return FileManager.default.fileExists(atPath: k.path)
            && FileManager.default.fileExists(atPath: c.path)
            && FileManager.default.fileExists(atPath: p.path)
    }

    // MARK: - Wrap (key-management) key, used for the login keychain unlock key

    static func wrapKeyURL() throws -> URL { try storageDirectory().appendingPathComponent("wrap-private-key.der") }
    static func wrapCertURL() throws -> URL { try storageDirectory().appendingPathComponent("wrap-certificate.der") }

    static func saveWrap(privateKey: SecKey, certificateDER: Data) throws {
        try refuseInWatchMode()
        var error: Unmanaged<CFError>?
        guard let keyData = SecKeyCopyExternalRepresentation(privateKey, &error) as Data? else {
            throw error?.takeRetainedValue() ?? KeyStoreError.failedToExportKey
        }
        try keyData.write(to: try wrapKeyURL(), options: .atomic)
        try certificateDER.write(to: try wrapCertURL(), options: .atomic)
    }

    static func hasWrapMaterial() -> Bool {
        guard let k = try? wrapKeyURL(), let c = try? wrapCertURL() else { return false }
        return FileManager.default.fileExists(atPath: k.path) && FileManager.default.fileExists(atPath: c.path)
    }
}

// MARK: - Watch-mode registration record (public data only)

extension KeyStore {
    static func watchCertURL() throws -> URL { try storageDirectory().appendingPathComponent("watch-certificate.der") }
    static func watchWrapCertURL() throws -> URL { try storageDirectory().appendingPathComponent("watch-wrap-certificate.der") }
    static func desiredStateURL() throws -> URL { try storageDirectory().appendingPathComponent("token-desired.txt") }
    static func appPathURL() throws -> URL { try storageDirectory().appendingPathComponent("app-path.txt") }

    static func setDesired(active: Bool) {
        try? (active ? "active" : "inactive").write(to: try desiredStateURL(), atomically: true, encoding: .utf8)
    }

    static func desiredActive() -> Bool {
        guard let u = try? desiredStateURL(), let s = try? String(contentsOf: u, encoding: .utf8) else { return false }
        return s.trimmingCharacters(in: .whitespacesAndNewlines) == "active"
    }
}

// MARK: - Agent registration record (MAC-12)

/// For a build without a Team ID, `SMAppService` pins the agent's launch to the
/// code hash it had when it was registered. A rebuilt or updated agent then
/// fails to start ("Launch Constraint Violation") until the app registers it
/// again. The app records the hash it registered and, on launch, re-registers
/// when the installed agent's hash differs.
enum AgentRegistrationRecord {
    static let fileName = "agent-cdhash.txt"

    /// Pure policy: re-register only an agent that is registered, whose current
    /// hash can be read, and whose hash differs from the recorded one.
    static func needsRefresh(registered: Bool, recorded: String?, current: String?) -> Bool {
        guard registered, let current else { return false }
        return recorded != current
    }

    static func recorded(in dir: URL) -> String? {
        guard let s = try? String(contentsOf: dir.appendingPathComponent(fileName), encoding: .utf8) else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    static func record(_ hash: String, in dir: URL) {
        try? hash.write(to: dir.appendingPathComponent(fileName), atomically: true, encoding: .utf8)
    }

    /// The code directory hash (cdhash) of a signed bundle or executable, as hex.
    static func codeHash(of url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(), &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let unique = dict[kSecCodeInfoUnique as String] as? Data else { return nil }
        return unique.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - How the app launches the agent (MAC-13)

/// With SIP on, launchd refuses to start an `SMAppService` agent from a build
/// without a Team ID: AMFI rejects the self-signed certificate chain, so the
/// launch constraint `SMAppService` records matches nothing ("Launch
/// Constraint Violation"). Such builds run the agent as a plain user
/// LaunchAgent instead, which has no launch constraint.
enum AgentLaunchPolicy {
    enum Method: Equatable { case smAppService, userLaunchAgent }

    static let label = "io.github.marcoslor.watchunlock.agent"

    static func method(teamID: String?) -> Method {
        guard let teamID, !teamID.isEmpty else { return .userLaunchAgent }
        return .smAppService
    }

    /// The Team ID in a bundle's or executable's signature, if any.
    static func teamID(of url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    static func userLaunchAgentURL() -> URL {
        let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(label).plist")
    }

    static func userLaunchAgentPlist(agentExecutable: String) -> [String: Any] {
        [
            "Label": label,
            "ProgramArguments": [agentExecutable, "--agent"],
            "MachServices": [TokenConstants.agentMachServiceName: true],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua",
        ]
    }

    /// MAC-18: only the launchd job runs the agent's service. launchd runs one copy
    /// of a job, and it sets `XPC_SERVICE_NAME` to the job's label. A copy opened
    /// by LaunchServices (Finder, Spotlight, a double-click) gets an
    /// `application.…` name, and a Terminal run gets none. Such a copy would race
    /// the real agent for the watch: both send with one session key, so the watch
    /// refuses one as a replay, and both add and remove the card and type
    /// (2026-12-02).
    static func shouldServe(environment: [String: String]) -> Bool {
        environment["XPC_SERVICE_NAME"] == label
    }

    /// MAC-18: a copy that doesn't serve opens the app only when LaunchServices
    /// started it (a double-click, Finder, Spotlight). Started by some other
    /// launchd job, such as an old install's leftover label, it quits quietly:
    /// opening the app there would repeat every time KeepAlive relaunches it.
    static func shouldOpenApp(environment: [String: String]) -> Bool {
        environment["XPC_SERVICE_NAME"]?.hasPrefix("application.") == true
    }

    /// MAC-20: macOS runs a quarantined app that wasn't moved by Finder from a
    /// random read-only copy under AppTranslocation. Its token extension can't
    /// reach ctkd there, so `sc_auth pair` finds no card, and every path the app
    /// records (agent plist, app path) points at a copy that disappears
    /// (2026-12-02: setup failed with error 255).
    static func isTranslocated(bundlePath: String) -> Bool {
        bundlePath.contains("/AppTranslocation/")
    }

    /// MAC-20: one spelling for a path, so `/var/...` and `/private/var/...` don't
    /// look like two installs and rewrite the agent's job each time.
    static func canonicalPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// MAC-20, MAC-21: the app executable the agent runs for `--card-on`/`--card-off`.
    /// The agent is the app's own executable (`WatchUnlock --agent`), so it runs
    /// itself; a recorded path goes stale when the app moves (2026-12-02: it
    /// still named a translocated copy of an older build). A standalone dev agent
    /// falls back to the recorded path, never a translocated one.
    static func hostAppExecutable(ownBundleIdentifier: String?, ownExecutable: String?, recorded: String?,
                                  isExecutable: (String) -> Bool) -> String? {
        if ownBundleIdentifier == TokenConstants.macAppBundleID, let ownExecutable, isExecutable(ownExecutable) {
            return ownExecutable
        }
        guard let recorded, !recorded.isEmpty, !isTranslocated(bundlePath: recorded),
              isExecutable(recorded) else { return nil }
        return recorded
    }

    /// MAC-12: which file an executable path names right now (device, inode,
    /// modification time). An update that replaces the file changes it even when
    /// the bytes are the same.
    struct ExecutableIdentity: Equatable {
        let device: UInt64
        let inode: UInt64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
    }

    static func executableIdentity(atPath path: String) -> ExecutableIdentity? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return ExecutableIdentity(device: UInt64(st.st_dev), inode: UInt64(st.st_ino),
                                  modifiedSeconds: Int(st.st_mtimespec.tv_sec),
                                  modifiedNanoseconds: Int(st.st_mtimespec.tv_nsec))
    }

    /// MAC-12: true when the agent's executable is no longer the file it started
    /// from, so the agent quits and launchd (KeepAlive) starts the new one.
    static func agentBinaryReplaced(startedWith: ExecutableIdentity?, now: ExecutableIdentity?) -> Bool {
        guard let startedWith else { return false }
        return now != startedWith
    }

    /// The app's command-line modes. The agent runs the card commands during an
    /// unlock attempt, so they must never restart the agent's job.
    static let commandLineModes: Set<String> = [
        "--card-on", "--card-off", "--card-status", "--ensure-registered",
        "--self-test-ctk", "--ensure-agent-approval", "--reset-local",
        "--agent",
    ]

    /// MAC-20: only opening the app, or `--refresh-agent`, refreshes the agent's job.
    static func refreshesAgent(arguments: [String]) -> Bool {
        commandLineModes.isDisjoint(with: arguments.dropFirst())
    }

    /// MAC-13: whether to unregister an SMAppService registration before using the
    /// user LaunchAgent. Our user job shares the bundled SMAppService plist's
    /// label, so SMAppService reports it as enabled; unregistering then makes smd
    /// boot out the running agent. Only a job our plist didn't load is dropped.
    static func shouldDropSMAppService(registered: Bool, launchctlPrint: String, plistPath: String) -> Bool {
        guard registered else { return false }
        let lines = launchctlPrint.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return !lines.contains("path = \(plistPath)")
    }

    /// True when `launchctl print gui/<uid>/<label>` shows our plist's job running.
    static func isUserAgentRunning(launchctlPrint: String, plistPath: String) -> Bool {
        let lines = launchctlPrint.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.contains("path = \(plistPath)") && lines.contains("state = running")
    }
}

/// MAC-23: the agent stays out of LaunchServices, so it can't ask which apps
/// run. The window process holds an exclusive `flock` on a file in the storage
/// folder for its whole life; the kernel drops the lock when the process ends,
/// even when it crashes.
enum WindowProcessPresence {
    static func lockURL() throws -> URL {
        try KeyStore.storageDirectory().appendingPathComponent("window-process.lock")
    }

    /// Takes the lock; returns the descriptor to keep open, or nil when another
    /// process holds it or the file can't be opened.
    static func claim(lockURL: URL) -> Int32? {
        let fd = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    /// A process holds the lock.
    static func isRunning(lockURL: URL) -> Bool {
        let fd = open(lockURL.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_SH | LOCK_NB) == 0 else { return true }
        flock(fd, LOCK_UN)
        return false
    }
}
