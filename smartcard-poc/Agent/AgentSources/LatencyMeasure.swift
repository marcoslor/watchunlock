import Foundation

/// `WatchUnlockAgent --latency N`: authenticated (protocol v2) timings.
///   cold connect, N pings (transport only), N signs + N ECDHs (include the
///   watch's gates + Keystore op; reported even if the watch rejects them,
///   e.g. "gate:bedtime", since a rejection is still a full round trip), and
///   5 × (disconnect → reconnect → first ping).
enum LatencyMeasure {
    static func pct(_ v: [Int]) -> String {
        guard !v.isEmpty else { return "n=0" }
        let s = v.sorted()
        let p = { (q: Double) in s[min(s.count - 1, Int((Double(s.count - 1) * q).rounded()))] }
        return "n=\(s.count) p50=\(p(0.5)) ms p95=\(p(0.95)) ms max=\(s.last!) ms"
    }

    static func ms(_ t0: Date) -> Int { Int(Date().timeIntervalSince(t0) * 1000) }

    static func run(rounds: Int) {
        let link = WatchRemoteSigner()
        print("latency rounds=\(rounds)")
        guard let cold = link.connectNow() else { print("cold connect FAILED"); return }
        print("cold scan+connect   \(cold) ms")

        var pings = [Int](), pingFail = 0
        for _ in 0..<rounds {
            let t = Date()
            do { try link.ping(); pings.append(ms(t)) } catch { pingFail += 1; if pingFail == 1 { print("ping error: \(error)") } }
        }
        print("ping   \(pct(pings)) fail=\(pingFail)")

        var signs = [Int](), signRej = [String: Int]()
        let digest = Data(repeating: 0x42, count: 32)
        for _ in 0..<rounds {
            let t = Date()
            do { _ = try link.sign(digest, algorithm: .ecdsaSignatureDigestX962SHA256); signs.append(ms(t)) }
            catch WatchRemoteSigner.LinkError.rejected(let why) { signs.append(ms(t)); signRej[why, default: 0] += 1 }
            catch { signRej["\(error)", default: 0] += 1 }
        }
        print("sign   \(pct(signs)) rejected=\(signRej)")

        var ecdhs = [Int](), ecdhRej = [String: Int]()
        let peer = Data([0x04]) + Data(repeating: 0, count: 64)  // replaced below with a real point
        let realPeer = (try? freshPoint()) ?? peer
        for _ in 0..<rounds {
            let t = Date()
            do { _ = try link.keyExchange(peerPublicKey: realPeer, algorithm: .ecdhKeyExchangeStandard, requestedSize: 32, sharedInfo: nil); ecdhs.append(ms(t)) }
            catch WatchRemoteSigner.LinkError.rejected(let why) { ecdhs.append(ms(t)); ecdhRej[why, default: 0] += 1 }
            catch { ecdhRej["\(error)", default: 0] += 1 }
        }
        print("ecdh   \(pct(ecdhs)) rejected=\(ecdhRej)")

        var reconnects = [Int](), firstPings = [Int]()
        for _ in 0..<5 {
            link.disconnect()
            Thread.sleep(forTimeInterval: 1.5)
            let t = Date()
            guard link.connectNow() != nil else { print("reconnect FAILED"); continue }
            reconnects.append(ms(t))
            let t2 = Date()
            if (try? link.ping()) != nil { firstPings.append(ms(t2)) }
        }
        print("reconnect (scan+connect)   \(pct(reconnects))")
        print("first ping after reconnect \(pct(firstPings))")

        let t = Date()
        do { try link.approve(macName: Host.current().localizedName ?? "Mac"); print("approve: APPROVED in \(ms(t)) ms") }
        catch { print("approve: NOT approved in \(ms(t)) ms: \(error)") }
        link.disconnect()
    }

    static func freshPoint() throws -> Data {
        let attrs: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits as String: 256]
        var err: Unmanaged<CFError>?
        guard let k = SecKeyCreateRandomKey(attrs as CFDictionary, &err), let pub = SecKeyCopyPublicKey(k),
              let d = SecKeyCopyExternalRepresentation(pub, &err) as Data? else { throw NSError(domain: "lat", code: 1) }
        return d
    }
}
