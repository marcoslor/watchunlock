import Foundation
import CryptoKit

/// `WatchUnlockAgent --pair`: pairs this Mac with the watch (see
/// `WatchPairingCrypto` for the protocol). Prints the 6-digit code; the user
/// confirms the same code on the watch (WatchUnlock app → "Pair new Mac").
/// On success the session key goes into the login keychain.
enum Pairing {
    static func run(macName: String) -> Int32 {
        let ble = WatchBleCentral()
        print("Scanning for the watch… (open WatchUnlock on the watch and tap \"Pair new Mac\")")
        guard case .success(let p) = ble.scan(timeout: 30),
              case .success = ble.connectAndPrepare(p, timeout: 20) else {
            print("PAIR FAILED: watch not reachable"); return 1
        }
        defer { ble.disconnect() }

        struct PairError: Error, CustomStringConvertible { let description: String
            func contains(_ s: String) -> Bool { description.contains(s) } }
        func send(_ type: UInt8, _ payload: Data) -> Result<Data, PairError> {
            let frame = WatchFraming.legacyEncode(type: type, payload: payload)
            switch ble.request(frame, timeout: 10) {
            case .failure(let e): return .failure(PairError(description: "transport: \(e)"))
            case .success(let raw):
                guard let f = WatchFraming.decode(raw) else { return .failure(PairError(description: "bad frame")) }
                if f.type == WatchFraming.typeError {
                    return .failure(PairError(description: String(data: f.payload, encoding: .utf8) ?? "error"))
                }
                guard f.nonce == frame.subdata(in: 4..<12) else { return .failure(PairError(description: "nonce mismatch")) }
                return .success(raw)
            }
        }

        // 1. HELLO → commitment
        let r1: Data
        switch send(WatchFraming.typePairHello, Data(macName.utf8.prefix(64))) {
        case .success(let r): r1 = r
        case .failure(let e):
            print("PAIR FAILED at hello: \(e)")
            if e.contains("pair:closed") { print("→ open the pairing window on the watch first (\"Pair new Mac\").") }
            return 1
        }
        guard let hello = WatchFraming.decode(r1)?.payload, hello.count >= 32 else {
            print("PAIR FAILED: bad commitment"); return 1
        }
        let commit = hello.prefix(32)
        let watchName = String(data: hello.suffix(from: 32), encoding: .utf8) ?? ""

        // 2. KEY → reveal
        let eph = P256.KeyAgreement.PrivateKey()
        let macPub = eph.publicKey.x963Representation
        let nonceM = WatchFraming.randomBytes(16)
        var keyPayload = macPub; keyPayload.append(nonceM)
        let r2: Data
        switch send(WatchFraming.typePairKey, keyPayload) {
        case .success(let r): r2 = r
        case .failure(let e): print("PAIR FAILED at key: \(e)"); return 1
        }
        guard let reveal = WatchFraming.decode(r2)?.payload, reveal.count == 81 else {
            print("PAIR FAILED: bad reveal"); return 1
        }
        let watchPub = reveal.subdata(in: 0..<65)
        let nonceW = reveal.subdata(in: 65..<81)
        guard WatchPairingCrypto.commit(watchPub: watchPub, nonceW: nonceW) == commit else {
            print("PAIR FAILED: watch commitment does not match (possible MITM)"); return 1
        }
        guard let peer = try? P256.KeyAgreement.PublicKey(x963Representation: watchPub),
              let z = try? eph.sharedSecretFromKeyAgreement(with: peer) else {
            print("PAIR FAILED: bad watch key"); return 1
        }
        let zData = z.withUnsafeBytes { Data($0) }
        let t = WatchPairingCrypto.transcript(macPub: macPub, watchPub: watchPub, nonceM: nonceM, nonceW: nonceW)
        let code = WatchPairingCrypto.code(transcript: t)
        // K_mac confirms PAIR_FINISH; the two channel keys encrypt requests
        // (K_m2w) and replies (K_w2m) respectively.
        let key = WatchPairingCrypto.sessionKey(sharedSecret: zData, macPub: macPub, watchPub: watchPub,
                                                nonceM: nonceM, nonceW: nonceW)
        let channelKeys = WatchPairingCrypto.channelKeys(sharedSecret: zData, macPub: macPub,
                                                         watchPub: watchPub, nonceM: nonceM, nonceW: nonceW)
        print("")
        print("    PAIRING CODE:  \(code.prefix(3)) \(code.suffix(3))")
        print("")
        print("Confirm on the watch only if it shows the same code. Waiting up to 120 s…")

        // 3. FINISH (poll)
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline {
            let finish = WatchFraming.legacyEncode(type: WatchFraming.typePairFinish, payload: Data())
            guard case .success(let raw) = ble.request(finish, timeout: 10),
                  let f = WatchFraming.decode(raw) else { Thread.sleep(forTimeInterval: 1); continue }
            if f.type == WatchFraming.typeError {
                print("PAIR FAILED: \(String(data: f.payload, encoding: .utf8) ?? "?")"); return 1
            }
            switch f.payload.first {
            case 1:
                guard WatchFraming.verifyLegacy(f, key: key), f.nonce == finish.subdata(in: 4..<12) else {
                    print("PAIR FAILED: key confirmation MAC invalid"); return 1
                }
                let st = WatchSessionKey.store(channelKeys)
                guard st == errSecSuccess else { print("PAIR FAILED: keychain store \(st)"); return 1 }
                try? WatchName.store(WatchName.strippingBluetoothSuffix(watchName))
                try? FileCounterStorage.shared.reset()
                print("PAIRED. Directional channel keys stored in the login keychain (item \"WatchUnlock paired watch channel keys\").")
                return 0
            case 2:
                print("PAIR REJECTED on the watch."); return 1
            default:
                Thread.sleep(forTimeInterval: 1)
            }
        }
        print("PAIR FAILED: timed out waiting for confirmation on the watch")
        return 1
    }
}
