import Foundation
import Security

/// Generates the P-256 key pair used by the POC. One EC key covers both
/// login (ECDSA signing) and keychain unlock (ECDH key exchange, via
/// `SecKeyCopyKeyExchangeResult`, which is available on macOS). An RSA-only
/// card was rejected by `sc_auth pair` for the keychain unlock key.
enum KeyGenerator {
    static func generate() throws -> SecKey {
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &error) else {
            throw error?.takeRetainedValue() ?? NSError(domain: "KeyGenerator", code: -1)
        }
        return key
    }

    /// Uncompressed EC point (04 || X || Y), the subjectPublicKeyInfo bit string.
    static func publicKeyData(for privateKey: SecKey) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let pub = SecKeyCopyPublicKey(privateKey),
              let data = SecKeyCopyExternalRepresentation(pub, &error) as Data? else {
            throw error?.takeRetainedValue() ?? NSError(domain: "KeyGenerator", code: -1)
        }
        return data
    }
}
