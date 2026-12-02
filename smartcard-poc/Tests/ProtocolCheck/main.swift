import Foundation
import CryptoKit

// Protocol v4 cross-language check. The vectors below are the same bytes as
// watch-app/app/src/test/kotlin/io/github/marcoslor/watchunlock/ProtocolV4Test.kt.
// This binary is built into $TMPDIR by Tests/run-protocol-check.sh; it never
// touches the live agent or token build folders.

private func unhex(_ s: String) -> Data {
    var d = Data()
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        d.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return d
}

private enum CheckError: Error, CustomStringConvertible {
    case mismatch(String)
    var description: String {
        switch self { case .mismatch(let s): return s }
    }
}

private final class MemoryCounterStorage: CounterStorage {
    var send: UInt64 = 0
    var received: UInt64 = 0
    func loadSend() throws -> UInt64 { send }
    func loadReceived() throws -> UInt64 { received }
    func saveSend(_ v: UInt64) throws { send = v }
    func saveReceived(_ v: UInt64) throws { received = v }
}

private var failures = 0
private var checks = 0
private func check(_ label: String, _ body: () throws -> Void) {
    checks += 1
    do { try body(); print("PASS \(label)") } // log-ok: fixed test label, no person's data
    catch { failures += 1; print("FAIL \(label): \(error)") } // log-ok: fixed test label and error code
}

// Fixed Z, Nm, Nw, macPub, watchPub (the v3 pairing vectors).
private let z = unhex("874cc88baf56772eba61b4ccb240ed93d96f2345b346d0e7f9d58a3a555535d0")
private let macPub = unhex("0460fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb67903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299")
private let watchPub = unhex("041ccbe91c075fc7f4f033bfa248db8fccd3565de94bbfb12f3c59ff46c271bf83ce4014c68811f9a21a1fdb2c0e6113e06db7ca93b7404e78dc7ccd5ca89a4ca9")
private let nm = unhex("11111111111111111111111111111111")
private let nw = unhex("22222222222222222222222222222222")

// Hard-coded in both tests; derived from the values above.
private let kM2w = unhex("c4c49167ec00a6111752198f339d45c0f4b49d1840aadf7a4923012401b46c7b")
private let kW2m = unhex("b047236f6b8b434d880ad9085c3ce30660b212aed31d16f523e444f29a79d732")
private let kMac = unhex("3c1e6c11f21e93d128e5bb303c24f57cb547ef5c6294d2a1e94020d2a095f6e5")
private let commit = unhex("4695c247d0e2d1153a5094a023122501ba1c45fd9285021ae91c70c65c1e13c7")
private let code = "931394"

private let keys = WatchChannelKeys(
    m2w: SymmetricKey(data: kM2w),
    w2m: SymmetricKey(data: kW2m)
)

private let ts: UInt64 = 1_794_800_000_123
private let replyTs: UInt64 = 1_794_800_000_456
private let ivReq = unhex("000102030405060708090a0b")
private let ivRsp = unhex("0c0d0e0f1011121314151617")
private let reqPayload = Data([0]) + Data(repeating: 0xAB, count: 32)
private let replyPayload = Data([0]) + Data(repeating: 0xCD, count: 32)

private let requestFrame = unhex(
    "575504020000000000000001000001a1e26a9c7b000102030405060708090a0b00000031" +
    "17bbe9331d8b74c663c9d741fbd2348c2de0384ca6e2b928e51888173f636da6b7f3b65" +
    "73826e8988bba0e190b921dbb14"
)
private let replyFrame = unhex(
    "575504020000000000000007000001a1e26a9dc80c0d0e0f101112131415161700000031" +
    "ea23f594814f84508b217a7e3b5fb7fde8993fe480753a12c310229b26e10ef98bc03187" +
    "acf8d1bb8b67c99e2afe9eca39"
)

private func encodeRequest(_ k: WatchChannelKeys = keys, counter: UInt64 = 1,
                           timestampMs: UInt64 = ts, iv: Data = ivReq,
                           payload: Data = reqPayload) throws -> Data {
    try WatchFraming.encodeRequest(type: WatchFraming.typeSign, payload: payload, keys: k,
                                   counter: counter, timestampMs: timestampMs, iv: iv)
}

private func encodeReply(_ k: WatchChannelKeys = keys, counter: UInt64 = 7,
                         requestCounter: UInt64 = 1, timestampMs: UInt64 = replyTs,
                         iv: Data = ivRsp, payload: Data = replyPayload,
                         type: UInt8 = WatchFraming.typeSign) throws -> Data {
    try WatchFraming.encodeReply(type: type, payload: payload, keys: k, counter: counter,
                                 requestCounter: requestCounter, timestampMs: timestampMs, iv: iv)
}

private func withLength(_ v: UInt64, _ frame: Data) -> Data {
    var bad = frame
    for i in 0..<4 { bad[32 + i] = UInt8((v >> (8 * (3 - i))) & 0xFF) }
    return bad
}

private func expectVerifyError(_ expected: WatchReplyError, _ raw: Data,
                               requestCounter: UInt64 = 1,
                               expectedType: UInt8 = WatchFraming.typeSign,
                               storage: CounterStorage = MemoryCounterStorage()) throws {
    let verifier = WatchReplyVerifier(keys: keys, storage: storage, requestCounter: requestCounter)
    do {
        _ = try verifier.verify(raw, expectedType: expectedType)
        throw CheckError.mismatch("reply was accepted")
    } catch let e as WatchReplyError {
        guard e.description == expected.description else {
            throw CheckError.mismatch("got \(e.description), wanted \(expected.description)")
        }
    }
}

// MARK: - Fixed vectors shared with the watch

check("K_m2w derivation matches the watch vector") {
    let derived = WatchPairingCrypto.channelKeys(sharedSecret: z, macPub: macPub, watchPub: watchPub,
                                                nonceM: nm, nonceW: nw)
    guard derived.m2w.withUnsafeBytes({ Data($0) }) == kM2w else {
        throw CheckError.mismatch("K_m2w mismatch")
    }
}

check("K_w2m derivation matches the watch vector") {
    let derived = WatchPairingCrypto.channelKeys(sharedSecret: z, macPub: macPub, watchPub: watchPub,
                                                nonceM: nm, nonceW: nw)
    guard derived.w2m.withUnsafeBytes({ Data($0) }) == kW2m else {
        throw CheckError.mismatch("K_w2m mismatch")
    }
}

check("pairing commit, code and K_mac still match the watch vectors") {
    let t = WatchPairingCrypto.transcript(macPub: macPub, watchPub: watchPub, nonceM: nm, nonceW: nw)
    guard WatchPairingCrypto.commit(watchPub: watchPub, nonceW: nw) == commit,
          WatchPairingCrypto.code(transcript: t) == code else {
        throw CheckError.mismatch("pairing commit/code mismatch")
    }
    let k = WatchPairingCrypto.sessionKey(sharedSecret: z, macPub: macPub, watchPub: watchPub,
                                                nonceM: nm, nonceW: nw)
    guard k.withUnsafeBytes({ Data($0) }) == kMac else { throw CheckError.mismatch("K_mac mismatch") }
}

check("fixed-IV request under K_m2w matches the watch byte for byte") {
    guard try encodeRequest() == requestFrame else { throw CheckError.mismatch("request frame mismatch") }
}

check("fixed-IV reply under K_w2m matches the watch byte for byte") {
    guard try encodeReply() == replyFrame else { throw CheckError.mismatch("reply frame mismatch") }
}

// MARK: - Reply acceptance

check("valid reply decrypts and advances the received counter") {
    let storage = MemoryCounterStorage()
    let verifier = WatchReplyVerifier(keys: keys, storage: storage, requestCounter: 1)
    let plain = try verifier.verify(replyFrame, expectedType: WatchFraming.typeSign)
    guard plain == replyPayload else { throw CheckError.mismatch("reply plaintext mismatch") }
    guard storage.received == 7 else { throw CheckError.mismatch("received counter not advanced") }
}

check("a Mac-encoded request reflected into the verifier is refused as decrypt") {
    let storage = MemoryCounterStorage()
    let reflected = try encodeRequest()      // counter 1, sealed with K_m2w
    try expectVerifyError(.decrypt, reflected, requestCounter: 1, storage: storage)
    guard storage.received == 0 else { throw CheckError.mismatch("received counter changed on reflection") }
}

check("control: under one shared key (v3) the same reflected request was accepted as a reply") {
    // Proves the test above exercises the real attack: the AAD matches, and
    // only the directional keys stop it.
    let shared = WatchChannelKeys(m2w: keys.m2w, w2m: keys.m2w)
    let reflected = try encodeRequest(shared)
    let storage = MemoryCounterStorage()
    let verifier = WatchReplyVerifier(keys: shared, storage: storage, requestCounter: 1)
    _ = try verifier.verify(reflected, expectedType: WatchFraming.typeSign)
    guard storage.received == 1 else { throw CheckError.mismatch("v3 control did not advance the counter") }
}

check("reply bound to a different request counter is refused as decrypt") {
    try expectVerifyError(.decrypt, replyFrame, requestCounter: 2)
}

check("well-formed version 3 reply is refused as version") {
    var v3 = replyFrame
    v3[2] = 3
    try expectVerifyError(.version, v3)
}

check("replayed reply is refused and stays refused after a restart") {
    let storage = MemoryCounterStorage()
    let first = WatchReplyVerifier(keys: keys, storage: storage, requestCounter: 1)
    _ = try first.verify(replyFrame, expectedType: WatchFraming.typeSign)
    let restarted = WatchReplyVerifier(keys: keys, storage: storage, requestCounter: 1)
    try expectVerifyError(.replay, replyFrame, storage: storage)
    _ = restarted
}

check("equal and lower reply counters are refused as replay") {
    for last: UInt64 in [7, 8] {
        let storage = MemoryCounterStorage()
        storage.received = last
        try expectVerifyError(.replay, replyFrame, storage: storage)
    }
}

check("out-of-order reply counter is refused as replay") {
    let storage = MemoryCounterStorage()
    let five = try encodeReply(counter: 5)
    let four = try encodeReply(counter: 4)
    let verifier = WatchReplyVerifier(keys: keys, storage: storage, requestCounter: 1)
    _ = try verifier.verify(five, expectedType: WatchFraming.typeSign)
    try expectVerifyError(.replay, four, storage: storage)
}

check("top-bit reply counter is refused as replay") {
    let frame = try encodeReply(counter: WatchFraming.maxCounter)
    try expectVerifyError(.replay, frame)
}

check("validly encrypted reply with the wrong type is refused") {
    let frame = try encodeReply(type: WatchFraming.typePing)
    try expectVerifyError(.wrongType, frame, expectedType: WatchFraming.typeSign)
}

check("new pairing keys refuse old frames and counters reset to zero") {
    let oldKeys = WatchChannelKeys(m2w: SymmetricKey(data: Data(repeating: 7, count: 32)), w2m: keys.w2m)
    let oldRequest = try encodeRequest(oldKeys)
    try expectVerifyError(.decrypt, oldRequest)
    let storage = MemoryCounterStorage()
    try storage.saveSend(42)
    try storage.saveReceived(42)
    try storage.reset()
    guard (try storage.loadSend()) == 0, (try storage.loadReceived()) == 0 else {
        throw CheckError.mismatch("counters did not reset")
    }
}

// MARK: - Strict parsing: refuse, never throw

check("tampering with every byte is refused without throwing") {
    for i in requestFrame.indices {
        var bad = requestFrame
        bad[i] ^= 0x01
        do {
            let verifier = WatchReplyVerifier(keys: keys, storage: MemoryCounterStorage(),
                                              requestCounter: 1)
            _ = try verifier.verify(bad, expectedType: WatchFraming.typeSign)
            throw CheckError.mismatch("byte \(i) was accepted")
        } catch let e as WatchReplyError {
            _ = e   // any refusal is fine
        }
    }
}

check("every prefix and one extra byte is refused without throwing") {
    for n in 0..<requestFrame.count {
        try expectVerifyError(.decrypt, Data(requestFrame.prefix(n)))
    }
    var longer = requestFrame
    longer.append(0)
    try expectVerifyError(.decrypt, longer)
}

check("hostile length fields are refused without throwing") {
    for len: UInt64 in [0xFFFFFFFF, 0x80000000, 0x7FFFFFFF, 15] {
        try expectVerifyError(.decrypt, withLength(len, requestFrame))
    }
}

check("a 513-byte frame is refused without throwing") {
    var big = requestFrame
    big.append(Data(repeating: 0, count: 513 - requestFrame.count))
    try expectVerifyError(.decrypt, withLength(477, big))
}

if failures > 0 {
    print("protocol-v4-check: FAIL (\(failures) of \(checks) checks failed)") // log-ok: assertion counts
    exit(1)
}
print("protocol-v4-check: PASS (\(checks) checks)") // log-ok: assertion count
