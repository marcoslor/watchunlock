import Foundation
import CryptoKit
import Security

typealias WatchFrameError = WatchFraming.FrameError
typealias WatchReplyError = WatchReplyVerifier.VerifyError

/// The two directional AES keys of one pairing (PROTOCOL.md, "Keys"). Requests
/// are sealed only with `m2w` and replies only with `w2m`; keeping the pair in
/// one value means a caller cannot pick the wrong half by accident.
struct WatchChannelKeys {
    let m2w: SymmetricKey
    let w2m: SymmetricKey

    init(m2w: SymmetricKey, w2m: SymmetricKey) {
        self.m2w = m2w
        self.w2m = w2m
    }

    /// 64 bytes `m2w || w2m`, as stored in the login keychain. Any other length
    /// means "not paired" (there is deliberately no v3 migration).
    init?(storedData: Data) {
        guard storedData.count == 64 else { return nil }
        m2w = SymmetricKey(data: storedData.prefix(32))
        w2m = SymmetricKey(data: storedData.suffix(32))
    }

    var storedData: Data {
        var d = m2w.withUnsafeBytes { Data($0) }
        d.append(w2m.withUnsafeBytes { Data($0) })
        return d
    }
}

/// Persisted 64-bit rolling counters, one pair per pairing (PROTOCOL.md,
/// "Rolling counters (replay)"). The send counter is saved before a frame
/// leaves; the received counter is saved before the Mac acts on a reply.
/// Storage is an interface so unit tests can use memory instead of a file.
protocol CounterStorage {
    func loadSend() throws -> UInt64
    func loadReceived() throws -> UInt64
    func saveSend(_ value: UInt64) throws
    func saveReceived(_ value: UInt64) throws
}

extension CounterStorage {
    /// A new pairing starts both counters at 0; the first frame sent is 1.
    func reset() throws {
        try saveSend(0)
        try saveReceived(0)
    }
}

/// BLE GATT UUIDs + message framing shared with the Wear OS app
/// (`watch-app/app/src/main/kotlin/io/github/marcoslor/watchunlock/`). Keep these in
/// sync with `WatchUnlockService` and `Framing.kt`.
///
/// Since protocol v2 every request (except the three pairing messages) goes
/// through the request characteristics (`charSignReq` → `charSignRsp`, and
/// `charEcdhReq` → `charEcdhRsp`); the watch dispatches on the frame type. The
/// read-only `charPublicKeys` / `charStatus` characteristics no longer return
/// data (they answer an `auth:required` error frame).
enum WatchProtocol {
    static let serviceUUID = "8d53dc1d-1db7-4cd3-868b-8a527460aa84"
    static let charPublicKeys = "8d53dc1d-1db7-4cd3-868b-8a527460aa85"
    static let charStatus = "8d53dc1d-1db7-4cd3-868b-8a527460aa86"
    static let charSignReq = "8d53dc1d-1db7-4cd3-868b-8a527460aa87"
    static let charSignRsp = "8d53dc1d-1db7-4cd3-868b-8a527460aa88"
    static let charEcdhReq = "8d53dc1d-1db7-4cd3-868b-8a527460aa89"
    static let charEcdhRsp = "8d53dc1d-1db7-4cd3-868b-8a527460aa8a"
}

/// Protocol v4 framing (PROTOCOL.md, "Frame"). Mirrors `Framing.kt` exactly.
///
///   [0..1]   magic "WU"
///   [2]      version = 4
///   [3]      type
///   [4..11]  sender's 64-bit rolling counter, big-endian
///   [12..19] timestamp, ms since epoch, big-endian
///   [20..31] IV, 12 bytes (chosen by the encrypting side)
///   [32..35] ciphertext length, big-endian, unsigned (payload length + 16)
///   [36..]   AES-256-GCM(K_dir, IV, payload,
///                        AAD = frame[0..<20] || requestCounter(8))
///
/// The three pairing messages keep the v2-style 56-byte layout, unauthenticated
/// (all-zero MAC field) and unencrypted, as before. PAIR_FINISH's confirmation
/// still uses an HMAC with K_mac on that legacy layout.
enum WatchFraming {
    static let version: UInt8 = 4
    static let legacyVersion: UInt8 = 2
    static let headerLen = 36
    static let legacyHeaderLen = 56
    static let ivLen = 12
    static let tagLen = 16
    static let aadCounterLen = 8
    static let maxFrameLen = 512
    static let maxCounter = UInt64(1) << 63

    static let typePublicKeys: UInt8 = 1
    static let typeSign: UInt8 = 2
    static let typeEcdh: UInt8 = 3
    static let typeStatus: UInt8 = 4
    static let typeError: UInt8 = 5
    static let typeApprove: UInt8 = 6
    static let typePing: UInt8 = 7
    static let typePairHello: UInt8 = 8
    static let typePairKey: UInt8 = 9
    static let typePairFinish: UInt8 = 10

    enum FrameError: Error, CustomStringConvertible {
        case decrypt, version, badFrame
        var description: String {
            switch self {
            case .decrypt: return "auth:decrypt"
            case .version: return "auth:version"
            case .badFrame: return "bad frame"
            }
        }
    }

    struct Frame {
        let version: UInt8
        let type: UInt8
        let counter: UInt64
        let timestampMs: UInt64
        let iv: Data
        let ciphertext: Data
        let raw: Data
        /// Legacy pairing frames only: nonce and all-zero MAC field.
        let nonce: Data?
        let legacyMAC: Data?
        /// Plaintext payload of a legacy (unencrypted) pairing frame.
        let payload: Data
    }

    /// Builds an authenticated v4 request with K_m2w. `requestCounter` is the
    /// request's own counter; the caller persists the send counter first.
    static func encodeRequest(type: UInt8, payload: Data, keys: WatchChannelKeys,
                              counter: UInt64, timestampMs: UInt64? = nil,
                              iv: Data? = nil) throws -> Data {
        try seal(type: type, payload: payload, key: keys.m2w, counter: counter,
                 timestampMs: timestampMs, iv: iv, requestCounter: counter)
    }

    /// Builds an authenticated v4 reply with K_w2m, bound to the request's
    /// counter. Only used by the cross-language vectors (the Mac never sends
    /// replies), but it keeps the two directions explicit on both sides.
    static func encodeReply(type: UInt8, payload: Data, keys: WatchChannelKeys,
                            counter: UInt64, requestCounter: UInt64,
                            timestampMs: UInt64? = nil, iv: Data? = nil) throws -> Data {
        try seal(type: type, payload: payload, key: keys.w2m, counter: counter,
                 timestampMs: timestampMs, iv: iv, requestCounter: requestCounter)
    }

    private static func seal(type: UInt8, payload: Data, key: SymmetricKey,
                             counter: UInt64, timestampMs: UInt64?, iv: Data?,
                             requestCounter: UInt64) throws -> Data {
        let chosenIV = iv ?? randomBytes(ivLen)
        guard chosenIV.count == ivLen else { throw FrameError.badFrame }
        guard payload.count + tagLen <= maxFrameLen - headerLen else { throw FrameError.badFrame }
        var out = Data(capacity: headerLen + payload.count + tagLen)
        out.append(contentsOf: [0x57, 0x55, version, type])
        out.append(bigEndian(counter, 8))
        out.append(bigEndian(timestampMs ?? nowMs(), 8))
        out.append(chosenIV)
        let box = try AES.GCM.seal(payload, using: key,
                                   nonce: AES.GCM.Nonce(data: chosenIV),
                                   authenticating: aad(Data(out.prefix(20)),
                                                       requestCounter: requestCounter))
        let ciphertext = box.ciphertext + box.tag
        out.append(bigEndian(UInt64(ciphertext.count), 4))
        out.append(ciphertext)
        return out
    }

    /// The v2-style unencrypted frame kept for the three pairing messages.
    /// With `key` the legacy MAC is filled in (PAIR_FINISH confirmation).
    static func legacyEncode(type: UInt8, payload: Data, key: SymmetricKey? = nil,
                             nonce: Data? = nil, timestampMs: UInt64? = nil) -> Data {
        var out = Data(capacity: legacyHeaderLen + payload.count)
        out.append(contentsOf: [0x57, 0x55, legacyVersion, type])
        let n = nonce ?? randomBytes(8)
        out.append(n.prefix(8))
        out.append(bigEndian(timestampMs ?? nowMs(), 8))
        out.append(Data(repeating: 0, count: 32))
        out.append(bigEndian(UInt64(payload.count), 4))
        out.append(payload)
        if let key {
            let mac = Data(HMAC<SHA256>.authenticationCode(for: legacyMACInput(out), using: key))
            out.replaceSubrange(20..<52, with: mac)
        }
        return out
    }

    /// AAD = frame[0..<20] || big-endian requestCounter (8 bytes).
    static func aad(_ header: Data, requestCounter: UInt64) -> Data {
        var d = Data(header.prefix(20))
        d.append(bigEndian(requestCounter, aadCounterLen))
        return d
    }

    /// Parses a frame strictly (PROTOCOL.md, "Frame"/"Sizes"): exact size,
    /// unsigned lengths, at most 512 bytes. Nothing here ever traps or throws;
    /// an unknown version still decodes so the caller can answer `auth:version`.
    static func decode(_ data: Data) -> Frame? {
        let frame = Data(data)
        guard frame.count >= 4, frame.count <= maxFrameLen else { return nil }
        let b = [UInt8](frame)
        guard b[0] == 0x57, b[1] == 0x55 else { return nil }
        let version = b[2]
        if version == legacyVersion {
            guard frame.count >= legacyHeaderLen else { return nil }
            let len = readBE32(b, 52)
            guard len <= UInt64(maxFrameLen - legacyHeaderLen),
                  frame.count == legacyHeaderLen + Int(len) else { return nil }
            return Frame(version: version, type: b[3], counter: 0, timestampMs: readBE64(b, 12),
                         iv: Data(repeating: 0, count: ivLen), ciphertext: Data(),
                         raw: frame,
                         nonce: frame.subdata(in: 4..<12),
                         legacyMAC: frame.subdata(in: 20..<52),
                         payload: frame.subdata(in: legacyHeaderLen..<(legacyHeaderLen + Int(len))))
        }
        guard frame.count >= headerLen else { return nil }
        let len = readBE32(b, 32)
        guard len >= UInt64(tagLen), len <= UInt64(maxFrameLen - headerLen),
              frame.count == headerLen + Int(len) else { return nil }
        return Frame(version: version, type: b[3], counter: readBE64(b, 4),
                     timestampMs: readBE64(b, 12),
                     iv: frame.subdata(in: 20..<32),
                     ciphertext: frame.subdata(in: headerLen..<(headerLen + Int(len))),
                     raw: frame,
                     nonce: nil, legacyMAC: nil, payload: Data())
    }

    /// Decrypts a reply with K_w2m. `requestCounter` binds it to its request.
    static func openReply(_ f: Frame, keys: WatchChannelKeys, requestCounter: UInt64) throws -> Data {
        guard f.version == version else { throw FrameError.version }
        guard f.ciphertext.count >= tagLen else { throw FrameError.decrypt }
        let box: AES.GCM.SealedBox
        do { box = try AES.GCM.SealedBox(combined: f.iv + f.ciphertext) }
        catch { throw FrameError.decrypt }
        do {
            return try AES.GCM.open(box, using: keys.w2m,
                                    authenticating: aad(Data(f.raw.prefix(20)), requestCounter: requestCounter))
        } catch {
            throw FrameError.decrypt
        }
    }

    /// Legacy PAIR_FINISH key confirmation (K_mac).
    static func legacyMACInput(_ frame: Data) -> Data {
        var d = Data(frame.prefix(20))
        d.append(frame.subdata(in: 52..<frame.count))
        return d
    }

    static func verifyLegacy(_ f: Frame, key: SymmetricKey) -> Bool {
        guard let mac = f.legacyMAC else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: legacyMACInput(f.raw), using: key)
    }

    static func nowMs() -> UInt64 { UInt64(Date().timeIntervalSince1970 * 1000) }

    static func randomBytes(_ n: Int) -> Data {
        var d = Data(count: n)
        let ok = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
        precondition(ok == errSecSuccess)
        return d
    }

    static func bigEndian(_ v: UInt64, _ n: Int) -> Data {
        var out = Data(count: n)
        for i in 0..<n { out[n - 1 - i] = UInt8((v >> (8 * i)) & 0xFF) }
        return out
    }

    private static func readBE64(_ b: [UInt8], _ at: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 { v = (v << 8) | UInt64(b[at + i]) }
        return v
    }

    /// Lengths are unsigned and stay wide until a caller has bounds-checked them.
    private static func readBE32(_ b: [UInt8], _ at: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<4 { v = (v << 8) | UInt64(b[at + i]) }
        return v
    }
}

/// Pure reply acceptance (PROTOCOL.md, "Rolling counters"). Checks, in order:
/// well-formed v4, decrypt with K_w2m bound to the outstanding request, counter
/// higher than the last accepted (saved before acting), expected type or ERROR.
struct WatchReplyVerifier {
    let keys: WatchChannelKeys
    let storage: CounterStorage
    let requestCounter: UInt64

    enum VerifyError: Error, CustomStringConvertible {
        case decrypt, replay, version, wrongType
        case storage(String)
        var description: String {
            switch self {
            case .decrypt: return "auth:decrypt"
            case .replay: return "auth:replay"
            case .version: return "auth:version"
            case .wrongType: return "unexpected reply type"
            case .storage(let s): return s
            }
        }
    }

    func verify(_ raw: Data, expectedType: UInt8) throws -> Data {
        guard let f = WatchFraming.decode(raw) else { throw VerifyError.decrypt }
        guard f.version == WatchFraming.version else { throw VerifyError.version }
        let plain: Data
        do { plain = try WatchFraming.openReply(f, keys: keys, requestCounter: requestCounter) }
        catch { throw VerifyError.decrypt }
        guard f.counter < WatchFraming.maxCounter else { throw VerifyError.replay }
        let last: UInt64
        do { last = try storage.loadReceived() }
        catch { throw VerifyError.storage("counter read failed") }
        guard f.counter > last else { throw VerifyError.replay }
        do { try storage.saveReceived(f.counter) }
        catch { throw VerifyError.storage("counter write failed") }
        guard f.type == expectedType || f.type == WatchFraming.typeError else {
            throw VerifyError.wrongType
        }
        return plain
    }
}

/// Pairing crypto (Mac side). Mirrors `Pairing.kt`.
///
///   1. Mac → watch  PAIR_HELLO  payload = Mac name (UTF-8)
///      watch → Mac  payload = commit(32) || watch name (UTF-8)
///   2. Mac → watch  PAIR_KEY    payload = macPub(65) || Nm(16)
///      watch → Mac  payload = watchPub(65) || Nw(16)   (commitment revealed)
///      Both sides:  T = macPub || watchPub || Nm || Nw
///                   code = BE32(SHA256("WU-code" || T)[0..<4]) mod 1_000_000
///                   Z    = ECDH(eph_mac, eph_watch)
///                   K_m2w = HKDF-SHA256(Z, Nm || Nw, "WU-m2w-v4" || macPub || watchPub, 32)
///                   K_w2m = HKDF-SHA256(Z, Nm || Nw, "WU-w2m-v4" || macPub || watchPub, 32)
///                   K_mac = HKDF-SHA256(Z, Nm || Nw, "WU-session-v1" || macPub || watchPub, 32)
///   3. Mac → watch  PAIR_FINISH (polled) → pending / confirmed (HMAC K_mac) / rejected
enum WatchPairingCrypto {
    static func commit(watchPub: Data, nonceW: Data) -> Data {
        var d = Data("WU-commit".utf8); d.append(watchPub); d.append(nonceW)
        return Data(SHA256.hash(data: d))
    }

    static func transcript(macPub: Data, watchPub: Data, nonceM: Data, nonceW: Data) -> Data {
        var t = Data(); t.append(macPub); t.append(watchPub); t.append(nonceM); t.append(nonceW)
        return t
    }

    static func code(transcript t: Data) -> String {
        var d = Data("WU-code".utf8); d.append(t)
        let h = [UInt8](SHA256.hash(data: d))
        let v = (UInt32(h[0]) << 24) | (UInt32(h[1]) << 16) | (UInt32(h[2]) << 8) | UInt32(h[3])
        return String(format: "%06u", v % 1_000_000)
    }

    /// The two directional AES-256-GCM keys for this pairing.
    static func channelKeys(sharedSecret z: Data, macPub: Data, watchPub: Data,
                            nonceM: Data, nonceW: Data) -> WatchChannelKeys {
        WatchChannelKeys(
            m2w: derive(z: z, infoPrefix: "WU-m2w-v4", macPub: macPub, watchPub: watchPub,
                        nonceM: nonceM, nonceW: nonceW),
            w2m: derive(z: z, infoPrefix: "WU-w2m-v4", macPub: macPub, watchPub: watchPub,
                        nonceM: nonceM, nonceW: nonceW)
        )
    }

    /// K_mac: only the PAIR_FINISH confirmation uses it.
    static func sessionKey(sharedSecret z: Data, macPub: Data, watchPub: Data,
                           nonceM: Data, nonceW: Data) -> SymmetricKey {
        derive(z: z, infoPrefix: "WU-session-v1", macPub: macPub, watchPub: watchPub,
               nonceM: nonceM, nonceW: nonceW)
    }

    private static func derive(z: Data, infoPrefix: String, macPub: Data, watchPub: Data,
                               nonceM: Data, nonceW: Data) -> SymmetricKey {
        var salt = Data(); salt.append(nonceM); salt.append(nonceW)
        var info = Data(infoPrefix.utf8); info.append(macPub); info.append(watchPub)
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: z),
                                      salt: salt, info: info, outputByteCount: 32)
    }
}
