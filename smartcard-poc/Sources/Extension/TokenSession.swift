import CryptoTokenKit
import os
import Security

private let log = Logger(subsystem: TokenConstants.logSubsystem, category: "session")

/// The token session. All cryptographic operations are forwarded through the
/// `RemoteSigner` seam; today that is a local software key, tomorrow it is the
/// watch over Bluetooth LE.
final class TokenSession: TKTokenSession, TKTokenSessionDelegate {

    private let signers: [String: RemoteSigner]

    init(token: TKToken, signers: [String: RemoteSigner]) {
        self.signers = signers
        super.init(token: token)
        self.delegate = self
    }

    // MARK: - Authentication ("no PIN")

    /// This is the crux of the POC.
    ///
    /// CryptoTokenKit establishes token authentication by calling this method
    /// with the operation being requested and the `constraint` that must be
    /// satisfied. To *require* a PIN, a token returns a
    /// `TKTokenPasswordAuthOperation` / `TKTokenSmartCardPINAuthOperation` and
    /// the system shows a PIN field. To say "no further authentication is
    /// needed", the token returns a bare `TKTokenAuthOperation` (the base
    /// class), per the header contract:
    ///
    ///   "When no authentication is actually needed ... return instance of
    ///    TKTokenAuthOperation class instead of any specific subclass."
    ///
    /// We return that unconditionally, and we also declare the key's operations
    /// as constraint `true` ("always allowed without any authentication") in
    /// TokenRegistrar. Both halves agree: no PIN.
    // NOTE: these delegate methods are optional ObjC protocol requirements, so a
    // Swift signature mismatch compiles silently and the system just reports
    // "does not implement sign". Each one is pinned to its exact ObjC selector.

    @objc(tokenSession:beginAuthForOperation:constraint:error:)
    func tokenSession(_ session: TKTokenSession,
                      beginAuthFor operation: TKTokenOperation,
                      constraint: Any) throws -> TKTokenAuthOperation {
        log.info("beginAuthForOperation operation=\(operation.rawValue, privacy: .public) constraint=\(String(describing: constraint), privacy: .public) -> returning bare TKTokenAuthOperation (no PIN)")
        return TKTokenAuthOperation()
    }

    // MARK: - Supported operations

    @objc(tokenSession:supportsOperation:usingKey:algorithm:)
    func tokenSession(_ session: TKTokenSession,
                      supports operation: TKTokenOperation,
                      keyObjectID: Any,
                      algorithm: TKTokenKeyAlgorithm) -> Bool {
        let isWrapKey = (keyObjectID as? String) == TokenConstants.wrapKeyObjectID
        let ok: Bool
        switch operation {
        case .signData: ok = !isWrapKey && Self.signatureAlgorithm(for: algorithm) != nil
        case .decryptData: ok = isWrapKey && Self.decryptionAlgorithm(for: algorithm) != nil
        case .performKeyExchange: ok = isWrapKey && Self.keyExchangeAlgorithm(for: algorithm) != nil
        default: ok = false
        }
        log.info("supportsOperation \(operation.rawValue, privacy: .public) key=\(String(describing: keyObjectID), privacy: .public) alg=\(String(describing: algorithm), privacy: .public) -> \(ok, privacy: .public)")
        return ok
    }

    // MARK: - Operations (routed through the RemoteSigner seam)

    @objc(tokenSession:signData:usingKey:algorithm:error:)
    func tokenSession(_ session: TKTokenSession,
                      sign dataToSign: Data,
                      keyObjectID: Any,
                      algorithm: TKTokenKeyAlgorithm) throws -> Data {
        log.info("signData key=\(String(describing: keyObjectID), privacy: .public) bytes=\(dataToSign.count, privacy: .public)")
        guard let secAlg = Self.signatureAlgorithm(for: algorithm) else {
            log.error("signData: unsupported algorithm")
            throw NSError(domain: TKErrorDomain, code: TKError.Code.badParameter.rawValue)
        }
        do { return try signer(for: keyObjectID).sign(dataToSign, algorithm: secAlg) }
        catch { log.error("signData failed: \(String(describing: error), privacy: .public)"); throw error }
    }

    @objc(tokenSession:decryptData:usingKey:algorithm:error:)
    func tokenSession(_ session: TKTokenSession,
                      decrypt ciphertext: Data,
                      keyObjectID: Any,
                      algorithm: TKTokenKeyAlgorithm) throws -> Data {
        log.info("decryptData key=\(String(describing: keyObjectID), privacy: .public) bytes=\(ciphertext.count, privacy: .public)")
        guard let secAlg = Self.decryptionAlgorithm(for: algorithm) else {
            log.error("decryptData: unsupported algorithm")
            throw NSError(domain: TKErrorDomain, code: TKError.Code.badParameter.rawValue)
        }
        do { return try signer(for: keyObjectID).decrypt(ciphertext, algorithm: secAlg) }
        catch { log.error("decryptData failed: \(String(describing: error), privacy: .public)"); throw error }
    }

    @objc(tokenSession:performKeyExchangeWithPublicKey:usingKey:algorithm:parameters:error:)
    func tokenSession(_ session: TKTokenSession,
                      performKeyExchange otherPartyPublicKeyData: Data,
                      keyObjectID: Any,
                      algorithm: TKTokenKeyAlgorithm,
                      parameters: TKTokenKeyExchangeParameters) throws -> Data {
        log.info("performKeyExchange key=\(String(describing: keyObjectID), privacy: .public) peerBytes=\(otherPartyPublicKeyData.count, privacy: .public) size=\(parameters.requestedSize, privacy: .public)")
        guard let secAlg = Self.keyExchangeAlgorithm(for: algorithm) else {
            log.error("performKeyExchange: unsupported algorithm \(String(describing: algorithm), privacy: .public)")
            throw NSError(domain: TKErrorDomain, code: TKError.Code.badParameter.rawValue)
        }
        do {
            return try signer(for: keyObjectID).keyExchange(peerPublicKey: otherPartyPublicKeyData, algorithm: secAlg,
                                          requestedSize: parameters.requestedSize,
                                          sharedInfo: parameters.sharedInfo)
        } catch { log.error("performKeyExchange failed: \(String(describing: error), privacy: .public)"); throw error }
    }

    private func signer(for keyObjectID: Any) throws -> RemoteSigner {
        guard let id = keyObjectID as? String, let s = signers[id] else {
            log.error("no key for objectID \(String(describing: keyObjectID), privacy: .public)")
            throw NSError(domain: TKErrorDomain, code: TKError.Code.objectNotFound.rawValue)
        }
        return s
    }

    // MARK: - Algorithm resolution

    private static let signAlgorithms: [SecKeyAlgorithm] = [
        .ecdsaSignatureDigestX962SHA256, .ecdsaSignatureMessageX962SHA256,
        .ecdsaSignatureDigestX962SHA384, .ecdsaSignatureMessageX962SHA384,
        .ecdsaSignatureDigestX962SHA512, .ecdsaSignatureMessageX962SHA512,
        .ecdsaSignatureDigestX962SHA1, .ecdsaSignatureDigestX962,
        .rsaSignatureMessagePKCS1v15SHA256, .rsaSignatureDigestPKCS1v15SHA256,
        .rsaSignatureMessagePKCS1v15SHA384, .rsaSignatureDigestPKCS1v15SHA384,
        .rsaSignatureMessagePKCS1v15SHA512, .rsaSignatureDigestPKCS1v15SHA512,
        .rsaSignatureMessagePSSSHA256, .rsaSignatureDigestPSSSHA256,
        .rsaSignatureMessagePSSSHA384, .rsaSignatureDigestPSSSHA384,
        .rsaSignatureMessagePSSSHA512, .rsaSignatureDigestPSSSHA512,
    ]

    private static let decryptAlgorithms: [SecKeyAlgorithm] = [
        // ECIES — what sc_auth asks for to wrap the login keychain unlock key
        .eciesEncryptionStandardVariableIVX963SHA512AESGCM, .eciesEncryptionCofactorVariableIVX963SHA512AESGCM,
        .eciesEncryptionStandardX963SHA512AESGCM, .eciesEncryptionCofactorX963SHA512AESGCM,
        .eciesEncryptionStandardVariableIVX963SHA384AESGCM, .eciesEncryptionCofactorVariableIVX963SHA384AESGCM,
        .eciesEncryptionStandardX963SHA384AESGCM, .eciesEncryptionCofactorX963SHA384AESGCM,
        .eciesEncryptionStandardVariableIVX963SHA256AESGCM, .eciesEncryptionCofactorVariableIVX963SHA256AESGCM,
        .eciesEncryptionStandardX963SHA256AESGCM, .eciesEncryptionCofactorX963SHA256AESGCM,
        .rsaEncryptionOAEPSHA256, .rsaEncryptionOAEPSHA1,
        .rsaEncryptionOAEPSHA384, .rsaEncryptionOAEPSHA512,
        .rsaEncryptionPKCS1,
    ]

    static func signatureAlgorithm(for algorithm: TKTokenKeyAlgorithm) -> SecKeyAlgorithm? {
        signAlgorithms.first { algorithm.supportsAlgorithm($0) }
    }

    private static let keyExchangeAlgorithms: [SecKeyAlgorithm] = [
        .ecdhKeyExchangeStandard, .ecdhKeyExchangeCofactor,
        .ecdhKeyExchangeStandardX963SHA256, .ecdhKeyExchangeCofactorX963SHA256,
        .ecdhKeyExchangeStandardX963SHA384, .ecdhKeyExchangeCofactorX963SHA384,
        .ecdhKeyExchangeStandardX963SHA512, .ecdhKeyExchangeCofactorX963SHA512,
        .ecdhKeyExchangeStandardX963SHA1, .ecdhKeyExchangeCofactorX963SHA1,
    ]

    static func keyExchangeAlgorithm(for algorithm: TKTokenKeyAlgorithm) -> SecKeyAlgorithm? {
        keyExchangeAlgorithms.first { algorithm.supportsAlgorithm($0) }
    }

    static func decryptionAlgorithm(for algorithm: TKTokenKeyAlgorithm) -> SecKeyAlgorithm? {
        decryptAlgorithms.first { algorithm.supportsAlgorithm($0) }
    }
}
