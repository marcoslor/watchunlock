import Foundation
import Security

/// Builds a self-signed X.509 certificate (EC P-256, ecdsa-with-SHA256) entirely in
/// Swift, using a minimal DER encoder. There is no public Security-framework
/// "create self-signed cert" API, so the TBS certificate is DER-encoded by
/// hand and signed with the RSA key.
enum CertBuilder {

    static func buildSelfSigned(privateKey: SecKey,
                                publicKeyData: Data,
                                commonName: String,
                                organization: String,
                                organizationalUnit: String,
                                keyUsage: UInt8 = 0x80) throws -> Data {
        let subject = name(commonName: commonName,
                           organization: organization,
                           organizationalUnit: organizationalUnit)
        let now = Date()
        let notBefore = now.addingTimeInterval(-3600)                       // 1h ago
        let notAfter = now.addingTimeInterval(10 * 365 * 24 * 3600)         // ~10 years
        let serial = UInt64.random(in: 1 ... (1 << 48))

        let tbs = tbsCertificate(subject: subject,
                                 publicKeyData: publicKeyData,
                                 serial: serial,
                                 notBefore: notBefore,
                                 notAfter: notAfter,
                                 keyUsage: keyUsage)

        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(privateKey,
                                                    .ecdsaSignatureMessageX962SHA256,
                                                    tbs as CFData,
                                                    &error) as Data? else {
            throw error?.takeRetainedValue() ?? NSError(domain: "CertBuilder", code: -1)
        }

        return DER.sequence(tbs + signatureAlgorithmID() + DER.bitString(signature))
    }

    /// Assembles a finished X.509 certificate from an already-signed TBS.
    /// `signature` is the ECDSA-SHA256 DER signature over SHA256(tbs).
    static func assemble(tbs: Data, signature: Data) -> Data {
        DER.sequence(tbs + signatureAlgorithmID() + DER.bitString(signature))
    }

    // MARK: - OIDs

    enum OID {
        static let rsaEncryption: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01] // 1.2.840.113549.1.1.1
        static let sha256WithRSA: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B] // 1.2.840.113549.1.1.11
        static let ecPublicKey: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]       // 1.2.840.10045.2.1
        static let prime256v1: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07] // 1.2.840.10045.3.1.7
        static let ecdsaWithSHA256: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02] // 1.2.840.10045.4.3.2
        static let keyUsage: [UInt8] = [0x55, 0x1D, 0x0F]       // 2.5.29.15
        static let commonName: [UInt8] = [0x55, 0x04, 0x03]     // 2.5.4.3
        static let organizationName: [UInt8] = [0x55, 0x04, 0x0A] // 2.5.4.10
        static let organizationalUnit: [UInt8] = [0x55, 0x04, 0x0B] // 2.5.4.11
    }

    // MARK: - Structure builders

    static func name(commonName: String, organization: String, organizationalUnit: String) -> Data {
        let cn = DER.set(DER.sequence(DER.oid(OID.commonName) + DER.utf8String(commonName)))
        let o = DER.set(DER.sequence(DER.oid(OID.organizationName) + DER.utf8String(organization)))
        let ou = DER.set(DER.sequence(DER.oid(OID.organizationalUnit) + DER.utf8String(organizationalUnit)))
        return DER.sequence(cn + o + ou)
    }

    static func rsaAlgorithmID() -> Data {
        DER.sequence(DER.oid(OID.rsaEncryption) + DER.null())
    }

    static func sha256WithRSASignatureAlgorithmID() -> Data {
        DER.sequence(DER.oid(OID.sha256WithRSA) + DER.null())
    }

    /// ecdsa-with-SHA256 (no parameters).
    static func signatureAlgorithmID() -> Data {
        DER.sequence(DER.oid(OID.ecdsaWithSHA256))
    }

    static func subjectPublicKeyInfo(publicKeyData: Data) -> Data {
        // publicKeyData is the uncompressed P-256 point (04 || X || Y).
        DER.sequence(DER.sequence(DER.oid(OID.ecPublicKey) + DER.oid(OID.prime256v1))
                     + DER.bitString(publicKeyData))
    }

    /// [3] EXPLICIT Extensions: critical KeyUsage.
    /// 0x80 = digitalSignature (login key), 0x08 = keyAgreement (wrap key).
    static func extensions(keyUsage: UInt8) -> Data {
        let usageBits = Data([0x03, 0x02, 0x03, keyUsage])        // BIT STRING, 3 unused bits
        let critical = Data([0x01, 0x01, 0xFF])                   // BOOLEAN TRUE
        let ext = DER.sequence(DER.oid(OID.keyUsage) + critical + DER.tag(0x04, usageBits))
        return DER.tag(0xA3, DER.sequence(ext))
    }

    static func tbsCertificate(subject: Data,
                               publicKeyData: Data,
                               serial: UInt64,
                               notBefore: Date,
                               notAfter: Date,
                               keyUsage: UInt8,
                               issuer: Data? = nil) -> Data {
        let version = DER.tag(0xA0, DER.integer(Data([0x02]))) // [0] EXPLICIT INTEGER 2 (v3)
        var serialBytes = Data()
        var s = serial
        while s > 0 {
            serialBytes.insert(UInt8(s & 0xFF), at: 0)
            s >>= 8
        }
        if serialBytes.isEmpty { serialBytes = Data([0x00]) }

        let validity = DER.sequence(DER.utcTime(notBefore) + DER.utcTime(notAfter))
        let spki = subjectPublicKeyInfo(publicKeyData: publicKeyData)

        let body = version
            + DER.integer(serialBytes)
            + signatureAlgorithmID()
            + (issuer ?? subject)   // issuer (self-signed when nil)
            + validity
            + subject               // subject
            + spki
            + extensions(keyUsage: keyUsage)
        return DER.sequence(body)
    }
}

/// Minimal DER (X.690) encoder — just enough for a self-signed certificate.
enum DER {
    static func length(_ length: Int) -> Data {
        if length < 0x80 {
            return Data([UInt8(length)])
        }
        var bytes = [UInt8]()
        var n = length
        while n > 0 {
            bytes.insert(UInt8(n & 0xFF), at: 0)
            n >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)]) + Data(bytes)
    }

    static func tag(_ tag: UInt8, _ content: Data) -> Data {
        Data([tag]) + length(content.count) + content
    }

    static func sequence(_ content: Data) -> Data { tag(0x30, content) }
    static func set(_ content: Data) -> Data { tag(0x31, content) }
    static func oid(_ bytes: [UInt8]) -> Data { tag(0x06, Data(bytes)) }
    static func null() -> Data { Data([0x05, 0x00]) }
    static func utf8String(_ s: String) -> Data { tag(0x0C, Data(s.utf8)) }
    static func bitString(_ content: Data) -> Data { tag(0x03, Data([0x00]) + content) }

    static func integer(_ value: Data) -> Data {
        var v = value
        while v.count > 1 && v.first == 0 { v = v.dropFirst() }
        if (v.first ?? 0) & 0x80 != 0 { v = Data([0x00]) + v }
        return tag(0x02, v)
    }

    static func utcTime(_ date: Date) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        return tag(0x17, Data(formatter.string(from: date).utf8))
    }
}
