import Foundation
import Security
import CryptoKit

// TokenProbe — drives the token's keys through the keychain to prove the full
// chain: keychain -> ctkd -> token extension -> (XPC) -> Agent.
//
// It finds the token's keys with `kSecAttrTokenID` + `kSecReturnRef`, then:
//   - signs a fixed message with key-1 (login key), and
//   - performs ECDH with key-2 (wrap key) against a fresh ephemeral peer key.
//
// Usage: TokenProbe [--list] [--rounds N]

let instanceID = "io.github.marcoslor.watchunlock.token.instance-1"
let tokenIDPrefix = "io.github.marcoslor.watchunlock.token:"
let key1Label = "WatchUnlock Auth Key"
let key2Label = "WatchUnlock Key Management Key"

func allTokenKeys() -> [(label: String, tokenID: String, key: SecKey)] {
    let query: [String: Any] = [
        kSecClass as String: kSecClassKey,
        kSecReturnRef as String: true,
        kSecReturnAttributes as String: true,
        kSecMatchLimit as String: kSecMatchLimitAll,
    ]
    var out: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &out)
    guard status == errSecSuccess, let items = out as? [[String: Any]] else {
        print("SecItemCopyMatching failed: \(status) (\(SecCopyErrorMessageString(status, nil) ?? "" as CFString))")
        return []
    }
    var result: [(String, String, SecKey)] = []
    for item in items {
        let label = item[kSecAttrLabel as String] as? String ?? "?"
        let tokenID = item[kSecAttrTokenID as String] as? String ?? "(none)"
        if let ref = item[kSecValueRef as String] {
            result.append((label, tokenID, (ref as! SecKey)))
        }
    }
    return result
}

func keys(for tokenID: String) -> [(label: String, key: SecKey)] {
    allTokenKeys().filter { $0.tokenID == tokenID }.map { ($0.label, $0.key) }
}

// CryptoTokenKit exposes token keys with `kSecAttrTokenID` = "<class-id>:<instance-id>".
let fullTokenID = tokenIDPrefix + instanceID

@discardableResult
func sign(key: SecKey, message: Data) throws -> Data {
    var error: Unmanaged<CFError>?
    guard let sig = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, message as CFData, &error) as Data? else {
        throw error?.takeRetainedValue() ?? NSError(domain: "TokenProbe", code: -1)
    }
    return sig
}

func ecdh(key: SecKey, peerPublic: SecKey) throws -> Data {
    var error: Unmanaged<CFError>?
    let params: [String: Any] = [SecKeyKeyExchangeParameter.requestedSize.rawValue as String: 32]
    guard let secret = SecKeyCopyKeyExchangeResult(key, .ecdhKeyExchangeStandardX963SHA256, peerPublic, params as CFDictionary, &error) as Data? else {
        throw error?.takeRetainedValue() ?? NSError(domain: "TokenProbe", code: -2)
    }
    return secret
}

func makeEphemeral() throws -> SecKey {
    var error: Unmanaged<CFError>?
    let attrs: [String: Any] = [
        kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
        kSecAttrKeySizeInBits as String: 256,
    ]
    guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &error) else {
        throw error?.takeRetainedValue() ?? NSError(domain: "TokenProbe", code: -3)
    }
    return key
}

func nowMs() -> UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }

let args = CommandLine.arguments
let listOnly = args.contains("--list")
let rounds = args.contains("--rounds")
    ? (Int(args[args.firstIndex(of: "--rounds")! + 1]) ?? 1)
    : 1

// 1. Discovery — match by token ID prefix, then by stable key label.
let discovered = keys(for: fullTokenID)
print("== keys with tokenID=\(fullTokenID): \(discovered.count)")
if discovered.isEmpty {
    print("== (diagnostic) all keychain keys by tokenID:")
    for k in allTokenKeys() {
        print("    tokenID=\(k.tokenID) label=\(k.label)")
    }
    exit(1)
}
for (label, _) in discovered { print("    label=\(label)") }

guard let key1 = discovered.first(where: { $0.label == key1Label })?.key else {
    print("FAIL: key-1 (\(key1Label)) not found"); exit(1)
}
guard let key2 = discovered.first(where: { $0.label == key2Label })?.key else {
    print("FAIL: key-2 (\(key2Label)) not found"); exit(1)
}
if listOnly { exit(0) }

// 2. Sign with key-1
let message = Data(repeating: 0x42, count: 32)
var signTimes: [UInt64] = []
var lastSig = Data()
for _ in 0..<rounds {
    let t0 = nowMs()
    let sig = try sign(key: key1, message: message)
    let dt = nowMs() - t0
    signTimes.append(dt)
    lastSig = sig
    print("sign(key-1) -> \(sig.count) bytes in \(dt) ms")
}

// Verify the returned signature against the token key's public key.
if !lastSig.isEmpty, let pub = SecKeyCopyPublicKey(key1) {
    var e: Unmanaged<CFError>?
    let ok = SecKeyVerifySignature(pub, .ecdsaSignatureMessageX962SHA256,
                                   message as CFData, lastSig as CFData, &e)
    print("verify sign(key-1): \(ok ? "PASS" : "FAIL")")
}

// 3. ECDH with key-2
let ephemeral = try makeEphemeral()
let peerPub = SecKeyCopyPublicKey(ephemeral)!
var ecdhTimes: [UInt64] = []
var lastSecret = Data()
for _ in 0..<rounds {
    let t0 = nowMs()
    let secret = try ecdh(key: key2, peerPublic: peerPub)
    let dt = nowMs() - t0
    ecdhTimes.append(dt)
    lastSecret = secret
    print("ecdh(key-2) -> \(secret.count) bytes in \(dt) ms")
}

// Verify the ECDH output equals the local computation from the same peer.
if !lastSecret.isEmpty, let tokenPub2 = SecKeyCopyPublicKey(key2) {
    var e: Unmanaged<CFError>?
    let params: [String: Any] = [SecKeyKeyExchangeParameter.requestedSize.rawValue as String: 32]
    if let local = SecKeyCopyKeyExchangeResult(ephemeral, .ecdhKeyExchangeStandardX963SHA256,
                                               tokenPub2, params as CFDictionary, &e) as Data? {
        print("verify ecdh(key-2): \(local == lastSecret ? "PASS" : "FAIL") (\(local.count) vs \(lastSecret.count) bytes)")
    } else {
        print("verify ecdh(key-2): FAIL (local computation)")
    }
}

func pct(_ xs: [UInt64], _ p: Double) -> Double {
    let s = xs.sorted()
    let idx = Int((Double(s.count - 1) * p).rounded())
    return Double(s[idx])
}
if rounds > 1 {
    print(String(format: "sign  p50=%.1f ms  p95=%.1f ms", pct(signTimes, 0.5), pct(signTimes, 0.95)))
    print(String(format: "ecdh  p50=%.1f ms  p95=%.1f ms", pct(ecdhTimes, 0.5), pct(ecdhTimes, 0.95)))
}
print("OK")
