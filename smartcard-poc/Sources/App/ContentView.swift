import SwiftUI
import CryptoKit
import Security

/// All key generation / registration is done synchronously on the main thread.
/// RSA-2048 key generation takes roughly a second, which is acceptable for a
/// POC and avoids any concurrency/`@Published` threading concerns.
@MainActor
final class AppModel: ObservableObject {
    @Published var status: String = "Idle"
    @Published var fingerprint: String = ""
    @Published var hexHash: String = ""
    @Published var storagePath: String = ""

    /// Generates (or loads) the key pair + self-signed certificate, stores them
    /// in shared storage, and registers the persistent token configuration.
    func generateAndRegister(delayMs: Int = 0, useAgent: Bool = false) {
        do {
            let privateKey: SecKey
            let publicKeyData: Data
            let certDER: Data

            if KeyStore.hasStoredMaterial(),
               let key = try? KeyStore.loadPrivateKey(),
               let cert = try? KeyStore.loadCertificateData(),
               let pub = try? KeyStore.loadPublicKeyData() {
                privateKey = key
                publicKeyData = pub
                certDER = cert
            } else {
                privateKey = try KeyGenerator.generate()
                publicKeyData = try KeyGenerator.publicKeyData(for: privateKey)
                certDER = try CertBuilder.buildSelfSigned(privateKey: privateKey,
                                                          publicKeyData: publicKeyData,
                                                          commonName: "SmartCardPoc Auth",
                                                          organization: "WatchUnlock",
                                                          organizationalUnit: "SmartCard POC")
                try KeyStore.save(privateKey: privateKey, certificateDER: certDER, publicKeyData: publicKeyData)
            }

            if !KeyStore.hasWrapMaterial() {
                let wrapKey = try KeyGenerator.generate()
                let wrapPub = try KeyGenerator.publicKeyData(for: wrapKey)
                let wrapCert = try CertBuilder.buildSelfSigned(privateKey: wrapKey,
                                                               publicKeyData: wrapPub,
                                                               commonName: "SmartCardPoc Key Management",
                                                               organization: "WatchUnlock",
                                                               organizationalUnit: "SmartCard POC",
                                                               keyUsage: 0x08)
                try KeyStore.saveWrap(privateKey: wrapKey, certificateDER: wrapCert)
            }
            let wrapCertDER = try Data(contentsOf: try KeyStore.wrapCertURL())

            try TokenRegistrar.register(certificateDER: certDER, wrapCertificateDER: wrapCertDER, delayMs: delayMs, useAgent: useAgent)

            // Keep the Agent's backend selector in sync: local mode must not
            // leave a stale "watch" selection behind for a later --use-agent run.
            if let dir = try? KeyStore.storageDirectory() {
                try? "local".write(to: dir.appendingPathComponent(TokenConstants.agentModeFileName),
                                   atomically: true, encoding: .utf8)
            }

            fingerprint = Self.sha1Fingerprint(certDER)
            hexHash = Self.sha1Hex(certDER)
            storagePath = (try? KeyStore.storageDirectory().path) ?? "?"
            status = "Token registered.\n\nPair it with:\nsc_auth pair -u \"$USER\" -h \(hexHash)"
        } catch {
            fingerprint = ""
            hexHash = ""
            status = "Error: \(error.localizedDescription)"
        }
    }

    /// Registers a token whose keys live on the watch. Everything goes through
    /// the Agent (which owns the paired, authenticated BLE link): it fetches the
    /// watch's public keys and has the watch sign both certificates' TBS with
    /// key-1. The token configuration is `useWatch` with no private key
    /// material anywhere on the Mac; leftover software keys are deleted.
    func generateAndRegisterFromWatch() {
        do {
            let dir = try KeyStore.storageDirectory()
            // Select watch mode first so the Agent routes key-1 to the watch.
            try "watch".write(to: dir.appendingPathComponent(TokenConstants.agentModeFileName),
                              atomically: true, encoding: .utf8)
            let agent = AgentClient()
            let key1Pub = try agent.publicKey(TokenConstants.keyObjectID)
            let key2Pub = try agent.publicKey(TokenConstants.wrapKeyObjectID)

            func watchSign(_ tbs: Data) throws -> Data {
                try agent.sign(TokenConstants.keyObjectID, tbs,
                               algorithm: SecKeyAlgorithm.ecdsaSignatureMessageX962SHA256.rawValue as String)
            }

            let loginName = CertBuilder.name(commonName: "WatchUnlock Login",
                                             organization: "WatchUnlock",
                                             organizationalUnit: "WatchUnlock")
            let now = Date()
            let notBefore = now.addingTimeInterval(-3600)
            let notAfter = now.addingTimeInterval(10 * 365 * 24 * 3600)

            let loginTBS = CertBuilder.tbsCertificate(
                subject: loginName, publicKeyData: key1Pub,
                serial: UInt64.random(in: 1...(1 << 48)),
                notBefore: notBefore, notAfter: notAfter, keyUsage: 0x80)
            let loginSig = try watchSign(loginTBS)
            // Verify the watch's signature before trusting the link/keys.
            guard Self.verify(message: loginTBS, signature: loginSig, publicKey: key1Pub) else {
                throw NSError(domain: "WatchUnlock", code: -6,
                              userInfo: [NSLocalizedDescriptionKey: "watch signature on the certificate does not verify"])
            }
            let loginCert = CertBuilder.assemble(tbs: loginTBS, signature: loginSig)

            let wrapTBS = CertBuilder.tbsCertificate(
                subject: loginName, publicKeyData: key2Pub,
                serial: UInt64.random(in: 1...(1 << 48)),
                notBefore: notBefore, notAfter: notAfter, keyUsage: 0x08,
                issuer: loginName)
            let wrapCert = CertBuilder.assemble(tbs: wrapTBS, signature: try watchSign(wrapTBS))

            try registerWatchCerts(login: loginCert, wrap: wrapCert)
            try loginCert.write(to: try KeyStore.watchCertURL(), options: .atomic)
            try wrapCert.write(to: try KeyStore.watchWrapCertURL(), options: .atomic)

            let purged = KeyStore.purgeLocalPrivateKeys()
            fingerprint = Self.sha1Fingerprint(loginCert)
            hexHash = Self.sha1Hex(loginCert)
            storagePath = dir.path
            status = "Token registered from WATCH keys (no private key on the Mac)."
                + (purged.isEmpty ? "" : "\nDeleted leftover software keys: \(purged.joined(separator: ", "))")
                + "\n\nPair it with:\nsc_auth pair -u \"$USER\" -h \(hexHash)"
        } catch {
            fingerprint = ""
            hexHash = ""
            status = "Error: \(error.localizedDescription)"
        }
    }

    /// Registers the saved watch certificates and records the desired state.
    private func registerWatchCerts(login: Data, wrap: Data) throws {
        try TokenRegistrar.register(certificateDER: login, wrapCertificateDER: wrap, useWatch: true)
        KeyStore.setDesired(active: true)
        try? Bundle.main.executablePath?.write(to: try KeyStore.appPathURL(), atomically: true, encoding: .utf8)
    }

    /// `--ensure-registered`: if the token should be active (last action was
    /// `--keys-from-watch`, not `--deactivate`) but ctkd has no configuration
    /// for it, re-register from the saved public certificates. No BLE needed.
    func ensureRegistered() -> Bool {
        guard KeyStore.desiredActive() else { status = "desired state is inactive; nothing to do"; return true }
        if TokenRegistrar.isRegistered() { status = "token configuration present"; return true }
        do {
            let login = try Data(contentsOf: try KeyStore.watchCertURL())
            let wrap = try Data(contentsOf: try KeyStore.watchWrapCertURL())
            try registerWatchCerts(login: login, wrap: wrap)
            hexHash = Self.sha1Hex(login)
            status = "token configuration was MISSING; re-registered from saved watch certificates"
            return true
        } catch {
            status = "Error: re-register failed: \(error.localizedDescription)"
            return false
        }
    }

    static func verify(message: Data, signature: Data, publicKey: Data) -> Bool {
        guard let k = try? P256.Signing.PublicKey(x963Representation: publicKey),
              let sig = try? P256.Signing.ECDSASignature(derRepresentation: signature) else { return false }
        return k.isValidSignature(sig, for: message)
    }

    /// Removes the token configuration and deletes the stored key material.
    func remove() {
        TokenRegistrar.remove()
        KeyStore.setDesired(active: false)
        if let dir = try? KeyStore.storageDirectory() {
            try? FileManager.default.removeItem(at: dir)
        }
        fingerprint = ""
        hexHash = ""
        storagePath = ""
        status = "Token configuration removed and stored key material deleted."
    }

    static func sha1Hex(_ data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02X", $0) }.joined()
    }

    static func sha1Fingerprint(_ data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("SmartCardPoc")
                .font(.title).bold()
            Text("A minimal CryptoTokenKit token with no PIN, to test whether macOS still shows a PIN field at the lock screen when unlocking with it.")
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack(spacing: 12) {
                Button("Generate / Register token") { model.generateAndRegister() }
                    .keyboardShortcut(.defaultAction)
                Button("Remove token") { model.remove() }
            }

            if !model.fingerprint.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Certificate SHA-1 fingerprint:")
                        .font(.headline)
                    Text(model.fingerprint)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                    Text("sc_auth pair -h value (no separators):")
                        .font(.headline)
                    Text(model.hexHash)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                    Text("Key material stored at: \(model.storagePath)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                }
            }

            Text(model.status)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .textBackgroundColor))
                .cornerRadius(6)

            Spacer()
        }
        .padding(24)
    }
}

/// Minimal synchronous client of the Agent's XPC service (for `--keys-from-watch`).
final class AgentClient {
    private let conn: NSXPCConnection
    init() {
        conn = NSXPCConnection(machServiceName: TokenConstants.agentMachServiceName)
        conn.remoteObjectInterface = NSXPCInterface(with: SmartCardAgentProtocol.self)
        conn.resume()
    }
    deinit { conn.invalidate() }

    private func call(_ invoke: (SmartCardAgentProtocol, @escaping (Data?, String?) -> Void) -> Void) throws -> Data {
        let sem = DispatchSemaphore(value: 0)
        var out: Data?; var err: String?
        let proxy = conn.remoteObjectProxyWithErrorHandler { e in err = "XPC: \(e.localizedDescription)"; sem.signal() } as! SmartCardAgentProtocol
        invoke(proxy) { d, e in out = d; err = e; sem.signal() }
        if sem.wait(timeout: .now() + 90) == .timedOut { err = "Agent timed out" }
        if let err { throw NSError(domain: "AgentClient", code: -1, userInfo: [NSLocalizedDescriptionKey: err]) }
        guard let out else { throw NSError(domain: "AgentClient", code: -2, userInfo: [NSLocalizedDescriptionKey: "no data from Agent"]) }
        return out
    }

    func publicKey(_ id: String) throws -> Data { try call { $0.publicKey(keyObjectID: id, withReply: $1) } }
    func sign(_ id: String, _ data: Data, algorithm: String) throws -> Data {
        try call { $0.sign(keyObjectID: id, data: data, algorithm: algorithm, withReply: $1) }
    }
}
