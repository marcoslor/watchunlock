import Foundation
import Security
import CryptoKit
import os

private let log = Logger(subsystem: "io.github.marcoslor.watchunlock.agent", category: "watch-signer")

/// The Agent's authenticated link to the watch, and a `RemoteSigner` that
/// forwards every operation over it. No private key lives on the Mac.
///
///   sign:          convert to a 32-byte digest (if the requested algorithm is
///                  a "message" variant) and ask the watch to sign it with its
///                  DIGEST_NONE, unlocked-device-required login key.
///   keyExchange:   send the peer point to the watch, receive the raw 32-byte
///                  ECDH secret, then apply the X9.63 KDF locally so the bytes
///                  match what `SecKeyCopyKeyExchangeResult` would return.
///   approve:       ask the watch to run its gates (on-wrist, unlocked, not
///                  bedtime/theater, RSSI ≥ threshold), buzz, and show
///                  "Unlocking <Mac>". Used by the Agent before it types.
///   decrypt:       unsupported on the watch.
///
/// Every request is protocol v4: AES-256-GCM with the paired K_m2w (replies
/// are opened with K_w2m), a persisted rolling counter and a timestamp. The
/// reply's AAD names the request's counter, and the reply's own counter must
/// exceed the last accepted one.
final class WatchRemoteSigner: RemoteSigner {
    private let lock = NSLock()
    private let ble = WatchBleCentral()
    private var cachedKeys: WatchChannelKeys?

    enum LinkError: Error, CustomStringConvertible {
        case notPaired
        case rejected(String)           // the watch answered with an authenticated error (gate etc.)
        case unauthenticatedReply(String)
        case badReply(String)
        case transport(String)

        var description: String {
            switch self {
            case .notPaired: return "not paired with a watch (run WatchUnlockAgent --pair)"
            case .rejected(let s): return "watch rejected: \(s)"
            case .unauthenticatedReply(let s): return "unauthenticated reply from watch: \(s)"
            case .badReply(let s): return "bad reply: \(s)"
            case .transport(let s): return "transport: \(s)"
            }
        }
    }

    init() {
        ble.onDisconnect = { log.info("watch link dropped") }
    }

    var isConnected: Bool { ble.isConnected }

    // MARK: - Connection management

    private func ensureConnectedLocked(scanTimeout: TimeInterval = 4.0, connectTimeout: TimeInterval = 4.0) throws {
        if ble.isConnected { return }
        let t0 = Date()
        guard case .success(let p) = ble.scan(timeout: scanTimeout) else {
            throw LinkError.transport("watch not discovered")
        }
        guard case .success = ble.connectAndPrepare(p, timeout: connectTimeout) else {
            throw LinkError.transport("watch connect failed")
        }
        log.info("connected to watch in \(Int(Date().timeIntervalSince(t0) * 1000), privacy: .public) ms")
    }

    /// Connects now (if not already connected). Returns the time it took, in ms
    /// (0 when the link was already up), or nil on failure.
    @discardableResult
    func connectNow(scanTimeout: TimeInterval = 4.0, connectTimeout: TimeInterval = 4.0) -> Int? {
        lock.lock(); defer { lock.unlock() }
        let t0 = Date()
        let was = ble.isConnected
        do { try ensureConnectedLocked(scanTimeout: scanTimeout, connectTimeout: connectTimeout) } catch {
            log.warning("connectNow failed: \(String(describing: error), privacy: .public)")
            return nil
        }
        recordReachable()
        return was ? 0 : Int(Date().timeIntervalSince(t0) * 1000)
    }

    private func recordReachable() {
        var snap = AgentStateStore.load()
        snap.lastReachableAt = Date().timeIntervalSince1970
        AgentStateStore.save(snap)
    }

    func disconnect() {
        lock.lock(); defer { lock.unlock() }
        ble.disconnect()
    }

    private func keysLocked() throws -> WatchChannelKeys {
        if let cachedKeys { return cachedKeys }
        guard let k = WatchSessionKey.load() else { throw LinkError.notPaired }
        cachedKeys = k
        return k
    }

    /// Drops the in-memory keys so the next request re-reads the keychain
    /// (after a new pairing).
    func reloadKey() {
        lock.lock(); defer { lock.unlock() }
        cachedKeys = nil
        _ = try? keysLocked()
    }

    /// Reads the session keys now, so any keychain prompt shows while the
    /// person is at the desktop, never first at the lock screen (MAC-14).
    @discardableResult
    func preloadKey() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return (try? keysLocked()) != nil
    }

    // MARK: - Authenticated request

    private func requestLocked(type: UInt8, payload: Data, channel: WatchBleCentral.Channel,
                               timeout: TimeInterval) throws -> Data {
        let keys = try keysLocked()
        let counters = FileCounterStorage.shared
        let next = try counters.loadSend() + 1
        guard next < WatchFraming.maxCounter else {
            // Not a LinkError: callers switch over every case of that enum.
            throw NSError(domain: "WatchRemoteSigner", code: -15,
                          userInfo: [NSLocalizedDescriptionKey: "send counter exhausted; pair again"])
        }
        try counters.saveSend(next)                    // saved before the frame leaves
        let frame = try WatchFraming.encodeRequest(type: type, payload: payload, keys: keys,
                                                   counter: next)
        let raw: Data
        switch ble.request(frame, channel: channel, timeout: timeout) {
        case .success(let r): raw = r
        case .failure(let e): throw LinkError.transport(String(describing: e))
        }
        guard let f = WatchFraming.decode(raw) else { throw LinkError.badReply("undecodable frame") }
        let verifier = WatchReplyVerifier(keys: keys, storage: counters, requestCounter: next)
        let plain: Data
        do {
            plain = try verifier.verify(raw, expectedType: type)
        } catch {
            // An unpaired watch can only answer with a legacy unauthenticated
            // ERROR; keep the one-shot key reload for that case.
            if case WatchReplyError.decrypt = error,
               f.version == WatchFraming.legacyVersion, f.type == WatchFraming.typeError {
                throw LinkError.unauthenticatedReply(String(data: f.payload, encoding: .utf8) ?? "?")
            }
            throw LinkError.badReply(String(describing: error))
        }
        if f.type == WatchFraming.typeError {
            throw LinkError.rejected(String(data: plain, encoding: .utf8) ?? "?")
        }
        return plain
    }

    /// Runs one request with the lock held, driven by `WatchRequestRetryMachine`
    /// (one reconnect retry on transport failure; one keychain reload on `auth:*`).
    /// `reconnect: false` skips the reconnect retry: SIGN and ECDH run while
    /// loginwindow waits, and a watch that went silent was never back within the
    /// 4 s rescan (2026-12-02 logs, every case "watch not discovered").
    func request(type: UInt8, payload: Data, channel: WatchBleCentral.Channel = .main,
                 timeout: TimeInterval = 12, reconnect: Bool = true) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        var retryMachine = WatchRequestRetryMachine()
        while true {
            do {
                try ensureConnectedLocked()
                let plain = try requestLocked(type: type, payload: payload, channel: channel, timeout: timeout)
                _ = retryMachine.handle(.attemptSucceeded)
                return plain
            } catch {
                let kind: WatchRequestRetryMachine.FailureKind
                if case LinkError.transport = error {
                    kind = .transport
                } else if case LinkError.unauthenticatedReply(let msg) = error, msg.hasPrefix("auth:") {
                    kind = .unauthenticatedAuthError
                } else {
                    kind = .rejectedOrOther
                }

                switch retryMachine.handle(.attemptFailed(kind)) {
                case .disconnectAndRetry where !reconnect:
                    log.warning("watch transport failed; no retry while loginwindow waits")
                    ble.disconnect()
                    throw error
                case .disconnectAndRetry:
                    log.warning("watch transport failed; reconnecting once")
                    ble.disconnect()
                case .reloadKeysAndRetry:
                    log.warning("watch returned unauthenticated auth error; reloading session keys once")
                    cachedKeys = nil
                case .rethrowError, .returnSuccess:
                    throw error
                }
            }
        }
    }

    // MARK: - High-level ops

    /// Authenticated ping (no gates, no keystore op). Measures the transport.
    func ping() throws { _ = try request(type: WatchFraming.typePing, payload: Data()) }

    /// One Mac-side RSSI reading of the connected watch (connects first if needed). nil on failure.
    func readRSSIOnce(timeout: TimeInterval = 2, scanTimeout: TimeInterval = 3.5) -> Int? {
        if !ble.isConnected, connectNow(scanTimeout: scanTimeout, connectTimeout: 3.5) == nil {
            return nil
        }
        lock.lock(); defer { lock.unlock() }
        if case .success(let r) = ble.readRSSI(timeout: timeout), r != 127 { return r }
        return nil
    }

    /// Asks the watch to approve an unlock. Returns the RSSI used on approval,
    /// or throws `.rejected("gate:…")` / `.transport(…)` otherwise.
    @discardableResult
    func approveWithRssi(macName: String, scanTimeout: TimeInterval = 3.5) throws -> (rssi: Int, approved: Bool) {
        guard connectNow(scanTimeout: scanTimeout, connectTimeout: 3.5) != nil else {
            lastAttemptRssi = nil
            throw LinkError.transport("watch unreachable")
        }
        let threshold = RssiPolicy.threshold()
        guard let firstRssi = readRSSIOnce(scanTimeout: scanTimeout) else {
            if !ble.isConnected {
                lastAttemptRssi = nil
                throw LinkError.transport("watch disconnected")
            }
            lastAttemptRssi = -127
            throw LinkError.rejected("rssi(-127<\(threshold))")
        }
        let secondRssi = RssiPolicy.needsSecondRead(firstRssi: firstRssi, threshold: threshold)
            ? readRSSIOnce(scanTimeout: scanTimeout)
            : nil
        if let secondRssi {
            log.info("approve rssi borderline \(firstRssi, privacy: .public), second read \(secondRssi, privacy: .public)")
        }
        let check = RssiPolicy.isInRange(firstRssi: firstRssi, secondRssi: secondRssi, threshold: threshold)
        lastAttemptRssi = check.effectiveRssi
        guard check.allowed else {
            log.info("approve refused on the Mac: rssi=\(check.effectiveRssi, privacy: .public) < \(threshold, privacy: .public)")
            throw LinkError.rejected("rssi(\(check.effectiveRssi)<\(threshold))")
        }
        var payload = Data([UInt8(bitPattern: Int8(clamping: check.effectiveRssi))])
        payload.append(Data(macName.utf8.prefix(64)))
        log.info("approve request rssi=\(check.effectiveRssi, privacy: .public) threshold=\(threshold, privacy: .public)")
        let rsp = try request(type: WatchFraming.typeApprove, payload: payload, timeout: 4)
        guard rsp.first == 1 else { throw LinkError.rejected("not approved") }
        recordReachable()
        return (check.effectiveRssi, true)
    }

    /// Asks the watch to approve an unlock. Returns normally on approval,
    /// throws `.rejected("gate:…")` otherwise.
    func approve(macName: String, scanTimeout: TimeInterval = 8.0) throws {
        _ = try approveWithRssi(macName: macName, scanTimeout: scanTimeout)
    }

    private(set) var lastAttemptRssi: Int?

    /// The watch's two unlock public keys (65-byte X9.63 points): key-1
    /// (login, SIGN) and key-2 (wrap, AGREE_KEY). Both unlocked-device-required.
    func publicKeys() throws -> (key1: Data, key2: Data) {
        let p = try request(type: WatchFraming.typePublicKeys, payload: Data())
        guard p.count >= 130 else { throw LinkError.badReply("public keys \(p.count) B") }
        return (p.subdata(in: 0..<65), p.subdata(in: 65..<130))
    }

    // MARK: - RemoteSigner

    func sign(_ data: Data, algorithm: SecKeyAlgorithm) throws -> Data {
        let digest: Data
        switch algorithm {
        case .ecdsaSignatureDigestX962SHA256, .ecdsaSignatureDigestX962SHA384,
             .ecdsaSignatureDigestX962SHA512, .ecdsaSignatureDigestX962:
            digest = data
        case .ecdsaSignatureMessageX962SHA256:
            digest = Data(SHA256.hash(data: data))
        case .ecdsaSignatureMessageX962SHA384:
            digest = Data(SHA384.hash(data: data))
        case .ecdsaSignatureMessageX962SHA512:
            digest = Data(SHA512.hash(data: data))
        default:
            throw NSError(domain: "WatchRemoteSigner", code: -12,
                          userInfo: [NSLocalizedDescriptionKey: "unsupported sign algorithm \(algorithm.rawValue)"])
        }
        log.info("sign via watch alg=\(algorithm.rawValue, privacy: .public) digest=\(digest.count, privacy: .public)B")
        var payload = Data([0])
        payload.append(digest)
        // A healthy watch signs in 0.26–0.45 s; a silent one used to hold the
        // lock screen for 12 s + a rescan. Fail in 3 s so the password comes back.
        let rsp = try request(type: WatchFraming.typeSign, payload: payload, timeout: 3, reconnect: false)
        // rsp = [variant][DER signature]
        guard rsp.count > 1 else { throw LinkError.badReply("empty signature") }
        return rsp.subdata(in: 1..<rsp.count)
    }

    func decrypt(_ data: Data, algorithm: SecKeyAlgorithm) throws -> Data {
        throw NSError(domain: "WatchRemoteSigner", code: -13,
                      userInfo: [NSLocalizedDescriptionKey: "decrypt is not supported on the watch (\(algorithm.rawValue))"])
    }

    func keyExchange(peerPublicKey: Data, algorithm: SecKeyAlgorithm,
                     requestedSize: Int, sharedInfo: Data?) throws -> Data {
        log.info("ecdh via watch alg=\(algorithm.rawValue, privacy: .public) peer=\(peerPublicKey.count, privacy: .public)B size=\(requestedSize, privacy: .public)")
        var payload = Data([0])
        payload.append(peerPublicKey)
        let rsp = try request(type: WatchFraming.typeEcdh, payload: payload, channel: .ecdh,
                              timeout: 3, reconnect: false)
        guard rsp.count > 1 else { throw LinkError.badReply("empty secret") }
        let raw = rsp.subdata(in: 1..<rsp.count)

        switch algorithm {
        case .ecdhKeyExchangeStandard, .ecdhKeyExchangeCofactor:
            return raw
        case .ecdhKeyExchangeStandardX963SHA256, .ecdhKeyExchangeCofactorX963SHA256:
            return X963KDF.derive(secret: raw, sharedInfo: sharedInfo, outputSize: requestedSize, hash: .sha256)
        case .ecdhKeyExchangeStandardX963SHA384, .ecdhKeyExchangeCofactorX963SHA384:
            return X963KDF.derive(secret: raw, sharedInfo: sharedInfo, outputSize: requestedSize, hash: .sha384)
        case .ecdhKeyExchangeStandardX963SHA512, .ecdhKeyExchangeCofactorX963SHA512:
            return X963KDF.derive(secret: raw, sharedInfo: sharedInfo, outputSize: requestedSize, hash: .sha512)
        default:
            throw NSError(domain: "WatchRemoteSigner", code: -14,
                          userInfo: [NSLocalizedDescriptionKey: "unsupported ECDH algorithm \(algorithm.rawValue)"])
        }
    }

    // MARK: - Test hooks (Agent CLI only)

    /// Sends hand-crafted frames to check the watch's request authentication.
    /// Returns one line per case.
    func authSelfTest() -> [String] {
        lock.lock(); defer { lock.unlock() }
        var out: [String] = []
        do { try ensureConnectedLocked() } catch { return ["connect FAILED: \(error)"] }
        guard let keys = try? keysLocked() else { return ["not paired"] }

        func framed(_ type: UInt8, _ payload: Data, counter: UInt64,
                    ts: UInt64? = nil, using k: WatchChannelKeys = keys) -> Data? {
            try? WatchFraming.encodeRequest(type: type, payload: payload, keys: k,
                                            counter: counter, timestampMs: ts)
        }
        func send(_ label: String, _ frame: Data?, requestCounter: UInt64) {
            guard let frame else { out.append("\(label): frame error"); return }
            switch ble.request(frame, timeout: 8) {
            case .success(let raw):
                guard let f = WatchFraming.decode(raw) else { out.append("\(label): undecodable reply"); return }
                let reason: String
                if let plain = try? WatchFraming.openReply(f, keys: keys, requestCounter: requestCounter) {
                    reason = f.type == WatchFraming.typeError
                        ? "ERROR \(String(data: plain, encoding: .utf8) ?? "?")"
                        : "OK type=\(f.type)"
                } else {
                    reason = "reply auth:decrypt"
                }
                out.append("\(label): \(reason)")
            case .failure(let e): out.append("\(label): transport \(e)")
            }
        }
        var c = (try? FileCounterStorage.shared.loadSend()) ?? 0
        func next() -> UInt64 { c += 1; try? FileCounterStorage.shared.saveSend(c); return c }

        let ping = WatchFraming.typePing
        let n1 = next()
        let good = framed(ping, Data(), counter: n1)
        send("1 valid ping           ", good, requestCounter: n1)
        send("2 replay of #1         ", good, requestCounter: n1)
        send("3 v2 legacy frame      ", WatchFraming.legacyEncode(type: ping, payload: Data()), requestCounter: 0)
        let n4 = next()
        let wrong = WatchChannelKeys(m2w: SymmetricKey(size: .bits256), w2m: keys.w2m)
        send("4 wrong key            ", framed(ping, Data(), counter: n4, using: wrong), requestCounter: n4)
        let n5 = next()
        send("5 stale ts (-6 s)      ", framed(ping, Data(), counter: n5, ts: WatchFraming.nowMs() - 6_000), requestCounter: n5)
        let n6 = next()
        send("6 future ts (+6 s)     ", framed(ping, Data(), counter: n6, ts: WatchFraming.nowMs() + 6_000), requestCounter: n6)
        let n7 = next()
        var tampered: Data?
        if var t = framed(WatchFraming.typeSign, Data([0]) + Data(repeating: 1, count: 32), counter: n7) {
            t[t.count - 1] ^= 0xFF
            tampered = t
        }
        send("7 tampered payload     ", tampered, requestCounter: n7)
        send("8 v1 legacy sign       ", {
            var f = WatchFraming.legacyEncode(type: WatchFraming.typeSign,
                                              payload: Data([0]) + Data(repeating: 1, count: 32))
            f[2] = 1
            return f
        }(), requestCounter: 0)
        let n9 = next()
        send("9 valid ping again     ", framed(ping, Data(), counter: n9), requestCounter: n9)
        return out
    }
}
