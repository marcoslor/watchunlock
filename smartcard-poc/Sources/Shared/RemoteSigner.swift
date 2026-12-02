import Foundation
import Security

/// The single seam in the token extension.
///
/// Today the private key is a software `SecKey` held on the Mac and
/// `LocalSigner` does the crypto locally. Later this protocol is reimplemented
/// to forward each request over Bluetooth LE to the watch, which holds the
/// private key. Nothing else in the extension (the driver, the token, the
/// session, or the "no PIN" configuration) needs to change.
///
/// The `data` argument is exactly what CryptoTokenKit passed to
/// `tokenSession(_:signData:...)` / `tokenSession(_:decryptData:...)`: for a
/// digest algorithm it is the digest; for a message algorithm it is the
/// message. The caller (the token session) already resolved the correct
/// `SecKeyAlgorithm` and simply forwards both.
protocol RemoteSigner {
    func sign(_ data: Data, algorithm: SecKeyAlgorithm) throws -> Data
    func decrypt(_ data: Data, algorithm: SecKeyAlgorithm) throws -> Data
    func keyExchange(peerPublicKey: Data, algorithm: SecKeyAlgorithm,
                     requestedSize: Int, sharedInfo: Data?) throws -> Data
}

/// Software implementation of `RemoteSigner` backed by a locally loaded
/// `SecKey`. This is the implementation swapped out for a Bluetooth call.
final class LocalSigner: RemoteSigner {
    private let privateKey: SecKey
    /// Artificial per-operation delay in milliseconds (R1 latency-tolerance
    /// experiment). Sleeps this long before each cryptographic operation so the
    /// lock-screen unlock path can be exercised at BLE-like round-trip times
    /// (250 / 1000 / 3000 / 8000 ms) without a watch attached.
    private let delayMs: Int

    init(privateKey: SecKey, delayMs: Int = 0) {
        self.privateKey = privateKey
        self.delayMs = delayMs
    }

    private func delay() {
        guard delayMs > 0 else { return }
        Thread.sleep(forTimeInterval: Double(delayMs) / 1000.0)
    }

    /// Public key as an X9.63 uncompressed point (`04 || X || Y`).
    func publicKeyData() throws -> Data {
        var error: Unmanaged<CFError>?
        guard let pub = SecKeyCopyPublicKey(privateKey),
              let data = SecKeyCopyExternalRepresentation(pub, &error) as Data? else {
            throw error?.takeRetainedValue() ?? NSError(domain: "LocalSigner", code: -4)
        }
        return data
    }

    func sign(_ data: Data, algorithm: SecKeyAlgorithm) throws -> Data {
        delay()
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(privateKey, algorithm, data as CFData, &error) else {
            throw error?.takeRetainedValue() ?? NSError(domain: "LocalSigner", code: -1)
        }
        return signature as Data
    }

    func decrypt(_ data: Data, algorithm: SecKeyAlgorithm) throws -> Data {
        delay()
        var error: Unmanaged<CFError>?
        guard let plaintext = SecKeyCreateDecryptedData(privateKey, algorithm, data as CFData, &error) else {
            throw error?.takeRetainedValue() ?? NSError(domain: "LocalSigner", code: -1)
        }
        return plaintext as Data
    }

    func keyExchange(peerPublicKey: Data, algorithm: SecKeyAlgorithm,
                     requestedSize: Int, sharedInfo: Data?) throws -> Data {
        delay()
        var error: Unmanaged<CFError>?
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
        ]
        guard let peer = SecKeyCreateWithData(peerPublicKey as CFData, attrs as CFDictionary, &error) else {
            throw error?.takeRetainedValue() ?? NSError(domain: "LocalSigner", code: -2)
        }
        var params: [String: Any] = [SecKeyKeyExchangeParameter.requestedSize.rawValue as String: requestedSize]
        if let sharedInfo { params[SecKeyKeyExchangeParameter.sharedInfo.rawValue as String] = sharedInfo }
        guard let result = SecKeyCopyKeyExchangeResult(privateKey, algorithm, peer,
                                                       params as CFDictionary, &error) else {
            throw error?.takeRetainedValue() ?? NSError(domain: "LocalSigner", code: -3)
        }
        return result as Data
    }
}
