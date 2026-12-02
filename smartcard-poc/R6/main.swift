import Foundation
import Security

// R6 test: prove that X963KDF.derive over the *raw* ECDH shared secret is
// byte-identical to what SecKeyCopyKeyExchangeResult returns for the X9.63 KDF
// algorithms, across SHA256/384/512, multiple requested sizes (single and
// multi-block KDF), and with/without SharedInfo.
//
// This is the contract the watch must satisfy: the watch returns the raw 32-byte
// secret (Android KeyAgreement), and the Mac applies X963KDF to reproduce
// exactly what a local software key would have produced.

func makeKey() throws -> SecKey {
    var error: Unmanaged<CFError>?
    let attrs: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                                 kSecAttrKeySizeInBits as String: 256]
    guard let k = SecKeyCreateRandomKey(attrs as CFDictionary, &error) else {
        throw error?.takeRetainedValue() ?? NSError(domain: "KDFTest", code: -1)
    }
    return k
}

func pub(_ k: SecKey) -> SecKey {
    SecKeyCopyPublicKey(k)!
}

func exchange(_ priv: SecKey, _ peerPub: SecKey, _ alg: SecKeyAlgorithm,
              _ size: Int, _ sharedInfo: Data?) throws -> Data {
    var error: Unmanaged<CFError>?
    var params: [String: Any] = [SecKeyKeyExchangeParameter.requestedSize.rawValue as String: size]
    if let sharedInfo { params[SecKeyKeyExchangeParameter.sharedInfo.rawValue as String] = sharedInfo }
    guard let r = SecKeyCopyKeyExchangeResult(priv, alg, peerPub, params as CFDictionary, &error) as Data? else {
        throw error?.takeRetainedValue() ?? NSError(domain: "KDFTest", code: -2)
    }
    return r
}

let algs: [(SecKeyAlgorithm, X963KDF.Hash, String)] = [
    (.ecdhKeyExchangeStandardX963SHA256, .sha256, "SHA256"),
    (.ecdhKeyExchangeStandardX963SHA384, .sha384, "SHA384"),
    (.ecdhKeyExchangeStandardX963SHA512, .sha512, "SHA512"),
    // cofactor == standard for P-256 (cofactor h = 1); assert that too.
    (.ecdhKeyExchangeCofactorX963SHA256, .sha256, "cofactor-SHA256"),
]

let sharedInfos: [(Data?, String)] = [
    (nil, "nil"),
    (Data(), "empty"),
    (Data("WatchUnlock-Info".utf8), "\"WatchUnlock-Info\""),
]

let sizes = [32, 16, 48, 64, 100]   // 100 forces a multi-block (3 x 32) KDF for SHA256

// Use a fixed private key + a fixed peer so the whole run is deterministic.
let priv = try makeKey()
let peer = try makeKey()
let peerPub = pub(peer)

// 1. Raw shared secret (the value Android KeyAgreement returns).
let rawZ = try exchange(priv, peerPub, .ecdhKeyExchangeStandard, 32, nil)
print("rawZ (standard ECDH) = \(rawZ.count) bytes: \(rawZ.map { String(format: "%02x", $0) }.joined())")

var failures = 0
var checks = 0
for (alg, hash, name) in algs {
    for (si, siName) in sharedInfos {
        for size in sizes {
            checks += 1
            let expected = try exchange(priv, peerPub, alg, size, si)
            let actual = X963KDF.derive(secret: rawZ, sharedInfo: si, outputSize: size, hash: hash)
            let ok = expected == actual
            if !ok {
                failures += 1
                print("FAIL  \(name) size=\(size) sharedInfo=\(siName)")
                print("      expected \(expected.map { String(format: "%02x", $0) }.joined())")
                print("      actual   \(actual.map { String(format: "%02x", $0) }.joined())")
            } else {
                print("PASS  \(name) size=\(size) sharedInfo=\(siName) -> \(expected.count) bytes")
            }
        }
    }
}

print("\n\(checks - failures)/\(checks) checks passed")
if failures == 0 {
    print("R6: X9.63 KDF byte-identical to SecKeyCopyKeyExchangeResult for all combos. OK")
} else {
    print("R6: FAILED \(failures) checks")
    exit(1)
}
