import Foundation
import Security

/// R3 measurement: cold discovery -> connect+prepare -> first sign, then n
/// steady-state sign + ECDH round trips (p50/p95), then a disconnect/reconnect.
/// Prints timings to stdout. Shared by `BleProbe` and the Agent's `--ble-measure`.
enum BleMeasure {

    static func run(rounds: Int) {
        let ble = WatchBleCentral()
        func nowMs() -> UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }

        // 1. Cold discovery.
        let t0 = nowMs()
        let scan = ble.scan(timeout: 25)
        guard case .success(let periph) = scan else {
            print("SCAN FAILED: \(scan)"); exit(1)
        }
        let discoverMs = nowMs() - t0
        print(String(format: "discover        %5llu ms", discoverMs))

        // 2. Connect + service/characteristic discovery + indication subscribe.
        let t1 = nowMs()
        let prep = ble.connectAndPrepare(periph, timeout: 25)
        guard case .success = prep else {
            print("PREPARE FAILED: \(prep)"); exit(1)
        }
        let prepareMs = nowMs() - t1
        print(String(format: "connect+prepare %5llu ms", prepareMs))

        // 3. Status + public keys.
        switch ble.readStatus(timeout: 10) {
        case .success(let s):
            let b = [UInt8](s)
            print("status          onBody=\(b.count > 0 ? b[0] : 255) keyguard=\(b.count > 1 ? b[1] : 255) bedtime=\(b.count > 2 ? b[2] : 255) theater=\(b.count > 3 ? b[3] : 255) batterySaver=\(b.count > 4 ? b[4] : 255)")
        case .failure(let e): print("status FAILED: \(e)")
        }
        var publicKeyBytes = Data()
        switch ble.readPublicKeys(timeout: 10) {
        case .success(let p): publicKeyBytes = p; print("publicKeys      \(p.count) bytes")
        case .failure(let e): print("publicKeys FAILED: \(e)")
        }

        // 4. First sign (part of "cold ... + first sign").
        let digest = Data(repeating: 0x42, count: 32)
        let t2 = nowMs()
        let firstSign = ble.sign(digest: digest, variant: 0, timeout: 10)
        let firstSignMs = nowMs() - t2
        switch firstSign {
        case .success(let sig): print(String(format: "first sign      %5llu ms  (%d bytes)", firstSignMs, sig.count))
        case .failure(let e): print("first sign FAILED: \(e)")
        }

        // 5. Steady-state round trips.
        let peerPoint = freshPeerPoint()
        var signTimes = [UInt64]()
        var ecdhTimes = [UInt64]()
        var signFail = 0, ecdhFail = 0
        for _ in 0..<rounds {
            let a = nowMs()
            if case .failure = ble.sign(digest: digest, variant: 0, timeout: 10) { signFail += 1 }
            signTimes.append(nowMs() - a)
        }
        for _ in 0..<rounds {
            let a = nowMs()
            if case .failure = ble.ecdh(peerPoint: peerPoint, variant: 0, timeout: 10) { ecdhFail += 1 }
            ecdhTimes.append(nowMs() - a)
        }
        print("sign  n=\(rounds) fail=\(signFail)  p50=\(pct(signTimes, 0.5)) ms  p95=\(pct(signTimes, 0.95)) ms  max=\(signTimes.max() ?? 0) ms")
        print("ecdh  n=\(rounds) fail=\(ecdhFail)  p50=\(pct(ecdhTimes, 0.5)) ms  p95=\(pct(ecdhTimes, 0.95)) ms  max=\(ecdhTimes.max() ?? 0) ms")

        // 5b. Byte-level verification: the watch's ECDSA signature must verify
        // against its advertised key-1 public key, and the watch's raw ECDH
        // secret must equal the Mac's local computation for the same peer
        // (R6: "against the watch's raw secret for the same peer").
        if publicKeyBytes.count >= 130 {
            let key1PubData = publicKeyBytes.subdata(in: 0..<65)
            let key2PubData = publicKeyBytes.subdata(in: 65..<130)
            var verr: Unmanaged<CFError>?
            let pubAttrs: [String: Any] = [
                kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
            ]
            if case .success(let sp) = ble.sign(digest: digest, variant: 0, timeout: 10), sp.count > 1 {
                let sig = sp.subdata(in: 1..<sp.count)
                if let key1 = SecKeyCreateWithData(key1PubData as CFData, pubAttrs as CFDictionary, &verr) {
                    let ok = SecKeyVerifySignature(key1, .ecdsaSignatureDigestX962SHA256, digest as CFData, sig as CFData, &verr)
                    print("verify signature   \(ok ? "PASS" : "FAIL") (\(sig.count) bytes)")
                } else { print("verify signature   FAIL: bad key") }
            } else { print("verify signature   FAIL: no sig") }

            let peerPriv = SecKeyCreateRandomKey([
                kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeySizeInBits as String: 256,
            ] as CFDictionary, nil)!
            let peerPub = SecKeyCopyPublicKey(peerPriv)!
            let peerPubData = SecKeyCopyExternalRepresentation(peerPub, nil)! as Data
            if case .success(let ep) = ble.ecdh(peerPoint: peerPubData, variant: 0, timeout: 10), ep.count > 1 {
                let watchSecret = ep.subdata(in: 1..<ep.count)
                if let key2 = SecKeyCreateWithData(key2PubData as CFData, pubAttrs as CFDictionary, &verr) {
                    let params = [SecKeyKeyExchangeParameter.requestedSize.rawValue as String: 32]
                    if let local = SecKeyCopyKeyExchangeResult(peerPriv, .ecdhKeyExchangeStandard, key2, params as CFDictionary, &verr) as Data? {
                        print("verify ecdh        \(watchSecret == local ? "PASS" : "FAIL") (\(watchSecret.count) vs \(local.count) bytes)")
                    } else { print("verify ecdh        FAIL: local compute") }
                } else { print("verify ecdh        FAIL: bad key") }
            } else { print("verify ecdh        FAIL: no secret") }
        }

        // 6. Disconnect + reconnect.
        ble.disconnect()
        usleep(500_000)
        let t3 = nowMs()
        let rescan = ble.scan(timeout: 25)
        guard case .success(let periph2) = rescan else {
            print("RESCAN FAILED: \(rescan)"); exit(1)
        }
        let reprep = ble.connectAndPrepare(periph2, timeout: 25)
        guard case .success = reprep else {
            print("REPREPARE FAILED: \(reprep)"); exit(1)
        }
        let rsign = ble.sign(digest: digest, variant: 0, timeout: 10)
        let reconnectMs = nowMs() - t3
        switch rsign {
        case .success: print(String(format: "reconnect+sign %5llu ms", reconnectMs))
        case .failure(let e): print(String(format: "reconnect+sign %5llu ms but sign failed: %@", reconnectMs, String(describing: e)))
        }

        ble.disconnect()
        print("OK")
    }

    private static func freshPeerPoint() -> Data {
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
        ]
        let key = SecKeyCreateRandomKey(attrs as CFDictionary, nil)!
        let pub = SecKeyCopyPublicKey(key)!
        return SecKeyCopyExternalRepresentation(pub, nil)! as Data
    }

    private static func pct(_ xs: [UInt64], _ p: Double) -> Double {
        let s = xs.sorted()
        let idx = Int((Double(s.count - 1) * p).rounded())
        return Double(s[idx])
    }
}
