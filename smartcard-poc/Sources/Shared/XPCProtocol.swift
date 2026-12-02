import Foundation
import Security
import CryptoKit

/// The XPC protocol between the token extension (client) and the Agent
/// (LaunchAgent server).
///
/// Types are limited to XPC-safe, `NSSecureCoding` values: `Data`, `String`,
/// `Int`. Crypto algorithms are passed as their `SecKeyAlgorithm.rawValue`
/// strings and re-created on the server with `SecKeyAlgorithm(rawValue:)`.
///
/// Every method takes a trailing reply block of `(Data?, String?)` — the result
/// data on success, or a human-readable error on failure. This avoids `NSError`
/// serialization pitfalls and keeps the wire contract trivially debuggable.
@objc protocol SmartCardAgentProtocol {
    /// Liveness check; returns the server's build tag.
    func ping(withReply reply: @escaping (String) -> Void)

    /// Returns the public key (X9.63 uncompressed point, `04 || X || Y`) for a
    /// key object ID. Needed later when the keys move to the watch.
    func publicKey(keyObjectID: String, withReply reply: @escaping (Data?, String?) -> Void)

    func sign(keyObjectID: String, data: Data, algorithm: String,
              withReply reply: @escaping (Data?, String?) -> Void)

    func decrypt(keyObjectID: String, data: Data, algorithm: String,
                 withReply reply: @escaping (Data?, String?) -> Void)

    func keyExchange(keyObjectID: String, peerPublicKey: Data, algorithm: String,
                     requestedSize: Int, sharedInfo: Data?,
                     withReply reply: @escaping (Data?, String?) -> Void)
}

/// The code-signing identifiers of the two XPC peers (UNLOCK-18, -19).
///
/// These are the values that appear in `identifier "…"` in a code-signing
/// requirement. They match the two bundles' `CFBundleIdentifier`s.
enum XPCPeerIdentifier {
    /// The CryptoTokenKit token extension (`io.github.marcoslor.watchunlock.token`).
    static let token = "io.github.marcoslor.watchunlock.token"
    /// The LaunchAgent (`io.github.marcoslor.watchunlock.agent`).
    static let agent = "io.github.marcoslor.watchunlock.agent"
}

/// The pure policy both XPC ends use to authenticate the other's signature.
///
/// A requirement binds an expected identifier to the SHA-1 of the *leaf*
/// certificate in the peer's signature. Both binaries must therefore be signed
/// by the same certificate. An ad-hoc signature has no certificate, so there is
/// no requirement to set: neither end connects (UNLOCK-18, -19).
enum XPCPeerPolicy {

    /// - Returns: `identifier "<id>" and certificate leaf = H"<40 lowercase hex>"`,
    ///   or nil when there is no usable certificate (an ad hoc signer) or when
    ///   the identifier cannot be embedded in a requirement safely.
    static func requirement(peerIdentifier: String, leafCertificateSHA1: Data?) -> String? {
        guard !peerIdentifier.isEmpty,
              peerIdentifier.utf8.allSatisfy({ isAllowed($0) }) else { return nil }
        guard let hash = leafCertificateSHA1, hash.count == 20 else { return nil }
        let hex = hash.map { String(format: "%02x", $0) }.joined()
        return "identifier \"\(peerIdentifier)\" and certificate leaf = H\"\(hex)\""
    }

    /// Only `[A-Za-z0-9.-]` may appear in a requirement's `identifier "…"` value;
    /// anything else (quotes, spaces, backslashes) could break out of it.
    private static func isAllowed(_ byte: UInt8) -> Bool {
        (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) ||
        (byte >= 48 && byte <= 57) || byte == 46 || byte == 45
    }

    /// The SHA-1 of the leaf certificate in our own code signature, or nil if
    /// the binary is signed ad hoc (or the signature can't be read).
    ///
    /// `SecCodeCopySelf` inspects the current process's own code, so it works
    /// inside the App Sandbox and needs no entitlement.
    static func ownLeafCertificateSHA1() -> Data? {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(rawValue: 0), &code) == errSecSuccess,
              let code else { return nil }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(rawValue: 0), &staticCode) == errSecSuccess,
              let staticCode else { return nil }

        var rawInfo: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode,
                                            SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &rawInfo) == errSecSuccess,
              let info = rawInfo as? [CFString: Any],
              let certificates = info[kSecCodeInfoCertificates] as? [SecCertificate],
              let leaf = certificates.first else { return nil }

        let der = SecCertificateCopyData(leaf) as Data
        return Data(Insecure.SHA1.hash(data: der))
    }
}
