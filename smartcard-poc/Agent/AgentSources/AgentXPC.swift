import Foundation
import Security
import os

/// The Agent's exported XPC object. Owns the `RemoteSigner` instances that do
/// the crypto. Today those are `LocalSigner`s over the same software keys the
/// SmartCardPoc host app wrote to `~/Library/Application Support/WatchUnlock/`;
/// this isolates the IPC question (R2). Later the signers forward to the watch
/// over BLE (R6), and the keys move off the Mac entirely.
final class AgentXPC: NSObject, NSXPCListenerDelegate, SmartCardAgentProtocol {

    private let log = Logger(subsystem: "io.github.marcoslor.watchunlock.agent", category: "xpc")

    /// The requirement every caller must meet, computed once (UNLOCK-18): the
    /// token with our leaf certificate, or, ad hoc, the token whose cdhash our
    /// own signature seals in Info.plist. Nil: no connection may be accepted.
    private let tokenRequirement: String?

    override init() {
        let leaf = XPCPeerPolicy.ownLeafCertificateSHA1()
        self.tokenRequirement = XPCPeerPolicy.tokenRequirement(
            ownLeafCertificateSHA1: leaf,
            pinnedTokenHash: XPCPeerPolicy.ownPinnedTokenHash())
        super.init()
        let policyState = tokenRequirement == nil ? "none" : (leaf != nil ? "certificate" : "pinned")
        log.info("xpc:policy mode=\(policyState, privacy: .public)")
    }

    /// One persistent, authenticated watch link so the BLE connection stays
    /// up across requests (and is shared with LockWatcher's approvals).
    let watchLink = WatchRemoteSigner()

    /// Called after the watch signed with the login key for the token
    /// (UNLOCK-28): only then is an unlock the watch's doing. It runs before
    /// the reply goes out, so it reaches the lock watcher before loginwindow
    /// can unlock with that signature. Set once at start, before the listener resumes.
    var onWatchSigned: (() -> Void)?

    /// The host app writes `agent-mode.txt` ("watch" or "local") when it
    /// registers the token. Read fresh per request so no Agent restart is
    /// needed when switching modes. A file that can't be read is refused,
    /// never treated as local (UNLOCK-23).
    private func watchMode() -> Bool {
        KeyStore.agentMode() == .watch
    }

    // Loaded fresh on each request so the agent picks up keys generated after
    // it was launched (and so the R2 stand-in has no stale-key footgun). The
    // read is a tiny DER file; caching is unnecessary for a POC.
    private func signer(for objectID: String) -> RemoteSigner? {
        switch KeyStore.agentMode() {
        case .watch:
            switch objectID {
            case TokenConstants.keyObjectID, TokenConstants.wrapKeyObjectID:
                return watchLink
            default:
                return nil
            }
        case .unreadable:
            log.error("xpc:refused reason=mode-unreadable key=\(objectID, privacy: .public)")
            return nil
        case .local:
            break
        }
        do {
            switch objectID {
            case TokenConstants.keyObjectID:
                return try LocalSigner(privateKey: KeyStore.loadPrivateKey())
            case TokenConstants.wrapKeyObjectID:
                return try LocalSigner(privateKey: KeyStore.privateKey(from: Data(contentsOf: KeyStore.wrapKeyURL())))
            default:
                return nil
            }
        } catch {
            log.warning("no key for \(objectID, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Public key for the watch mode, via an authenticated PUBLIC_KEYS request
    /// (key-1 = login SIGN key, key-2 = wrap AGREE_KEY key; both
    /// unlocked-device-required on the watch).
    private func watchPublicKey(for objectID: String) -> Data? {
        do {
            let keys = try watchLink.publicKeys()
            switch objectID {
            case TokenConstants.keyObjectID: return keys.key1
            case TokenConstants.wrapKeyObjectID: return keys.key2
            default: return nil
            }
        } catch {
            log.error("watch public keys: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    // MARK: - NSXPCListenerDelegate

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        guard let requirement = tokenRequirement else {
            // No certificate and no valid pinned token hash: refuse every caller.
            log.error("xpc:refused reason=agent-unsigned")
            return false
        }
        // Set before resume(): a caller that does not match never reaches the
        // exported object (UNLOCK-18).
        newConnection.setCodeSigningRequirement(requirement)
        newConnection.exportedInterface = NSXPCInterface(with: SmartCardAgentProtocol.self)
        newConnection.exportedObject = self
        newConnection.resume()
        log.info("xpc:accepted")
        return true
    }

    // MARK: - SmartCardAgentProtocol

    func ping(withReply reply: @escaping (String) -> Void) {
        reply("pong")
    }

    func publicKey(keyObjectID: String, withReply reply: @escaping (Data?, String?) -> Void) {
        if watchMode() {
            if let data = watchPublicKey(for: keyObjectID) { reply(data, nil) }
            else { reply(nil, "watch public key unavailable for \(keyObjectID)") }
            return
        }
        guard let signer = signer(for: keyObjectID) as? LocalSigner else {
            reply(nil, "no such key: \(keyObjectID)")
            return
        }
        do { reply(try signer.publicKeyData(), nil) }
        catch { reply(nil, String(describing: error)) }
    }

    func sign(keyObjectID: String, data: Data, algorithm: String,
              withReply reply: @escaping (Data?, String?) -> Void) {
        guard let signer = signer(for: keyObjectID) else {
            log.error("sign: no such key \(keyObjectID, privacy: .public)")
            reply(nil, "no such key: \(keyObjectID)")
            return
        }
        let alg = SecKeyAlgorithm(rawValue: algorithm as CFString)
        log.info("sign key=\(keyObjectID, privacy: .public) alg=\(algorithm, privacy: .public) bytes=\(data.count, privacy: .public)")
        do {
            let sig = try signer.sign(data, algorithm: alg)
            log.info("sign key=\(keyObjectID, privacy: .public) -> \(sig.count, privacy: .public) bytes")
            if keyObjectID == TokenConstants.keyObjectID, signer is WatchRemoteSigner {
                onWatchSigned?()
            }
            reply(sig, nil)
        } catch {
            log.error("sign failed: \(String(describing: error), privacy: .public)")
            reply(nil, String(describing: error))
        }
    }

    func decrypt(keyObjectID: String, data: Data, algorithm: String,
                 withReply reply: @escaping (Data?, String?) -> Void) {
        guard let signer = signer(for: keyObjectID) else {
            log.error("decrypt: no such key \(keyObjectID, privacy: .public)")
            reply(nil, "no such key: \(keyObjectID)")
            return
        }
        let alg = SecKeyAlgorithm(rawValue: algorithm as CFString)
        log.info("decrypt key=\(keyObjectID, privacy: .public) alg=\(algorithm, privacy: .public) bytes=\(data.count, privacy: .public)")
        do {
            let pt = try signer.decrypt(data, algorithm: alg)
            log.info("decrypt key=\(keyObjectID, privacy: .public) -> \(pt.count, privacy: .public) bytes")
            reply(pt, nil)
        } catch {
            log.error("decrypt failed: \(String(describing: error), privacy: .public)")
            reply(nil, String(describing: error))
        }
    }

    func keyExchange(keyObjectID: String, peerPublicKey: Data, algorithm: String,
                     requestedSize: Int, sharedInfo: Data?,
                     withReply reply: @escaping (Data?, String?) -> Void) {
        guard let signer = signer(for: keyObjectID) else {
            log.error("keyExchange: no such key \(keyObjectID, privacy: .public)")
            reply(nil, "no such key: \(keyObjectID)")
            return
        }
        let alg = SecKeyAlgorithm(rawValue: algorithm as CFString)
        log.info("keyExchange key=\(keyObjectID, privacy: .public) alg=\(algorithm, privacy: .public) peerBytes=\(peerPublicKey.count, privacy: .public) size=\(requestedSize, privacy: .public) sharedInfo=\(sharedInfo?.count ?? -1, privacy: .public)")
        do {
            let secret = try signer.keyExchange(peerPublicKey: peerPublicKey, algorithm: alg,
                                                requestedSize: requestedSize, sharedInfo: sharedInfo)
            log.info("keyExchange key=\(keyObjectID, privacy: .public) -> \(secret.count, privacy: .public) bytes")
            reply(secret, nil)
        } catch {
            log.error("keyExchange failed: \(String(describing: error), privacy: .public)")
            reply(nil, String(describing: error))
        }
    }
}
