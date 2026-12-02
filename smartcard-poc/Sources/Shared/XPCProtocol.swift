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
    /// The LaunchAgent. It is the app's own executable run as `WatchUnlock --agent`
    /// (MAC-21), so it carries the app's identifier and macOS lists one program
    /// for Accessibility, Bluetooth and the keychain.
    static let agent = "io.github.marcoslor.watchunlock"
}

/// The pure policy both XPC ends use to authenticate the other's signature.
///
/// A certificate build binds an expected identifier to the SHA-1 of the *leaf*
/// certificate in the peer's signature, so both binaries must be signed by the
/// same certificate. An ad hoc build has no certificate; it binds the
/// identifier to an exact code hash instead (UNLOCK-18, -19, THREAT-MODEL.md
/// "Ad hoc builds"):
/// - the agent requires the token's cdhash, which `macos/build.sh` writes into
///   the app's Info.plist (`pinnedTokenHashKey`) before signing the app; the
///   agent is the app's own executable (MAC-21);
/// - the token validates its own containing app, checks that pin is its own
///   cdhash, and requires that app's cdhash.
/// With neither a certificate nor a valid pin there is no requirement, and
/// neither end connects.
enum XPCPeerPolicy {

    /// The app Info.plist key holding the token's cdhash (40 hex digits).
    static let pinnedTokenHashKey = "WatchUnlockTokenCDHash"

    /// - Returns: `identifier "<id>" and certificate leaf = H"<40 lowercase hex>"`,
    ///   or nil when there is no usable certificate (an ad hoc signer) or when
    ///   the identifier cannot be embedded in a requirement safely.
    static func requirement(peerIdentifier: String, leafCertificateSHA1: Data?) -> String? {
        guard !peerIdentifier.isEmpty,
              peerIdentifier.utf8.allSatisfy({ isAllowed($0) }) else { return nil }
        guard let hash = leafCertificateSHA1, hash.count == 20 else { return nil }
        return "identifier \"\(peerIdentifier)\" and certificate leaf = H\"\(hexString(hash))\""
    }

    /// - Returns: `identifier "<id>" and cdhash H"<40 lowercase hex>"`, or nil
    ///   when the hash is not 20 bytes or the identifier is unsafe.
    static func requirement(peerIdentifier: String, cdhash: Data?) -> String? {
        guard !peerIdentifier.isEmpty,
              peerIdentifier.utf8.allSatisfy({ isAllowed($0) }) else { return nil }
        guard let cdhash, cdhash.count == 20 else { return nil }
        return "identifier \"\(peerIdentifier)\" and cdhash H\"\(hexString(cdhash))\""
    }

    /// Exactly 40 hex digits (either case) to 20 bytes; anything else is nil.
    static func cdhash(fromHex text: String?) -> Data? {
        guard let text else { return nil }
        let bytes = Array(text.utf8)
        guard bytes.count == 40 else { return nil }
        var out = Data(capacity: 20)
        var i = 0
        while i < 40 {
            guard let hi = nibble(bytes[i]), let lo = nibble(bytes[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
            i += 2
        }
        return out
    }

    /// What the agent requires of a caller (UNLOCK-18): the leaf certificate
    /// when the agent has one, else the token's pinned cdhash, else nothing.
    static func tokenRequirement(ownLeafCertificateSHA1: Data?, pinnedTokenHash: String?) -> String? {
        if let leaf = ownLeafCertificateSHA1 {
            return requirement(peerIdentifier: XPCPeerIdentifier.token, leafCertificateSHA1: leaf)
        }
        return requirement(peerIdentifier: XPCPeerIdentifier.token, cdhash: cdhash(fromHex: pinnedTokenHash))
    }

    /// What the token requires of the agent (UNLOCK-19): the leaf certificate
    /// when the token has one. Ad hoc, the agent bundle found in the token's
    /// own app must have validated (`agentCDHash`) and must pin this token's
    /// own cdhash; then its exact cdhash is required. Otherwise nothing.
    static func agentRequirement(ownLeafCertificateSHA1: Data?, ownCDHash: Data?,
                                 agentCDHash: Data?, agentPinnedTokenHash: String?) -> String? {
        if let leaf = ownLeafCertificateSHA1 {
            return requirement(peerIdentifier: XPCPeerIdentifier.agent, leafCertificateSHA1: leaf)
        }
        guard let ownCDHash, ownCDHash.count == 20,
              let pinned = cdhash(fromHex: agentPinnedTokenHash),
              pinned == ownCDHash else { return nil }
        return requirement(peerIdentifier: XPCPeerIdentifier.agent, cdhash: agentCDHash)
    }

    /// `<X>.app/Contents/PlugIns/<token>.appex` → `<X>.app`, whose executable is
    /// the agent (MAC-21); nil when the token is not inside an app's PlugIns.
    static func agentBundleURL(tokenBundleURL: URL) -> URL? {
        let token = tokenBundleURL.standardizedFileURL
        let plugIns = token.deletingLastPathComponent()
        let contents = plugIns.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard token.pathExtension == "appex",
              plugIns.lastPathComponent == "PlugIns",
              contents.lastPathComponent == "Contents",
              app.pathExtension == "app" else { return nil }
        return app
    }

    private static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 97...102: return c - 87
        case 65...70: return c - 55
        default: return nil
        }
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
        guard let staticCode = ownStaticCode() else { return nil }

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

    /// Our own code hash (the first 20 bytes of the code directory hash), or nil.
    static func ownCDHash() -> Data? {
        guard let staticCode = ownStaticCode() else { return nil }
        return signingInfo(staticCode)?[kSecCodeInfoUnique] as? Data
    }

    /// The token cdhash pinned in our own Info.plist, read only after our own
    /// static signature validates, so the value is the one the signature sealed.
    static func ownPinnedTokenHash() -> String? {
        guard let staticCode = ownStaticCode(),
              SecStaticCodeCheckValidity(staticCode, SecCSFlags(rawValue: 0), nil) == errSecSuccess,
              let plist = signingInfo(staticCode)?[kSecCodeInfoPList] as? [String: Any] else { return nil }
        return plist[pinnedTokenHashKey] as? String
    }

    /// The agent bundle at `url`, if its static signature validates with the
    /// agent's identifier: its cdhash and its sealed pin (UNLOCK-19).
    static func validatedAgentIdentity(at url: URL) -> (cdhash: Data, pinnedTokenHash: String?)? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(rawValue: 0), &staticCode) == errSecSuccess,
              let staticCode else { return nil }
        var identifierRequirement: SecRequirement?
        guard SecRequirementCreateWithString("identifier \"\(XPCPeerIdentifier.agent)\"" as CFString,
                                             SecCSFlags(rawValue: 0), &identifierRequirement) == errSecSuccess,
              SecStaticCodeCheckValidity(staticCode, SecCSFlags(rawValue: 0), identifierRequirement) == errSecSuccess,
              let info = signingInfo(staticCode),
              let cdhash = info[kSecCodeInfoUnique] as? Data, cdhash.count == 20 else { return nil }
        let plist = info[kSecCodeInfoPList] as? [String: Any]
        return (cdhash, plist?[pinnedTokenHashKey] as? String)
    }

    private static func ownStaticCode() -> SecStaticCode? {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(rawValue: 0), &code) == errSecSuccess,
              let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(rawValue: 0), &staticCode) == errSecSuccess else { return nil }
        return staticCode
    }

    private static func signingInfo(_ staticCode: SecStaticCode) -> [CFString: Any]? {
        var rawInfo: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: 0), &rawInfo) == errSecSuccess else {
            return nil
        }
        return rawInfo as? [CFString: Any]
    }
}
