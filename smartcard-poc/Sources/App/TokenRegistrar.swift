import Foundation
import CryptoTokenKit
import Security

enum TokenRegistrarError: Error {
    case invalidCertificate
    case noDriverConfiguration(String)
    case failedToCreateKeychainItems
}

/// Registers (and unregisters) the persistent token configuration.
///
/// This is the macOS 10.15+ `TKTokenDriver.Configuration` /
/// `TKToken.Configuration` mechanism: no physical reader is needed, and the
/// configuration persists across app launches and reboots until removed.
enum TokenRegistrar {

    /// Adds the certificate + key item for this token to the driver's
    /// configuration so the system exposes them (and the extension can serve
    /// the cryptographic operations).
    static func register(certificateDER: Data, wrapCertificateDER: Data, delayMs: Int = 0, useAgent: Bool = false, useWatch: Bool = false) throws {
        guard let cert = SecCertificateCreateWithData(nil, certificateDER as CFData) else {
            throw TokenRegistrarError.invalidCertificate
        }

        let configs = TKTokenDriver.Configuration.driverConfigurations
        guard let driverConfig = configs[TokenConstants.classID] else {
            throw TokenRegistrarError.noDriverConfiguration(TokenConstants.classID)
        }

        let tokenConfig = driverConfig.addTokenConfiguration(for: TokenConstants.instanceID)

        guard let certItem = TKTokenKeychainCertificate(certificate: cert, objectID: TokenConstants.certObjectID) else {
            throw TokenRegistrarError.failedToCreateKeychainItems
        }
        certItem.label = "SmartCardPoc Auth Certificate"

        guard let keyItem = TKTokenKeychainKey(certificate: cert, objectID: TokenConstants.keyObjectID) else {
            throw TokenRegistrarError.failedToCreateKeychainItems
        }
        keyItem.label = "WatchUnlock Auth Key"
        keyItem.canSign = true
        keyItem.canDecrypt = false
        keyItem.canPerformKeyExchange = false
        keyItem.isSuitableForLogin = true

        // ---------------------------------------------------------------------
        // The crux of this POC: express "no PIN required".
        //
        // `TKTokenOperationConstraint` is documented as:
        //   - true  -> "the operation is always allowed without any
        //              authentication needed"
        //   - false -> "the operation is never allowed"
        //   - anything else -> an opaque value the extension interprets (e.g.
        //     a smart card extension might use the string "PIN").
        //
        // We set the sign and decrypt operations to `true` so the system knows
        // these private-key operations require no authentication. Combined with
        // the extension's `beginAuthForOperation` returning a bare
        // `TKTokenAuthOperation` (see TokenSession), this is the complete
        // "no PIN" configuration.
        // ---------------------------------------------------------------------
        keyItem.constraints = [
            NSNumber(value: TKTokenOperation.signData.rawValue): true,
            NSNumber(value: TKTokenOperation.decryptData.rawValue): true,
            NSNumber(value: TKTokenOperation.performKeyExchange.rawValue): true,
        ]

        // Second identity: the key-management ("wrap") key. ctkbind looks for a
        // separate RSA-decrypt / ECDH key to wrap the login keychain unlock key,
        // like PIV slot 9D.
        guard let wrapCert = SecCertificateCreateWithData(nil, wrapCertificateDER as CFData),
              let wrapCertItem = TKTokenKeychainCertificate(certificate: wrapCert, objectID: TokenConstants.wrapCertObjectID),
              let wrapKeyItem = TKTokenKeychainKey(certificate: wrapCert, objectID: TokenConstants.wrapKeyObjectID) else {
            throw TokenRegistrarError.failedToCreateKeychainItems
        }
        wrapCertItem.label = "SmartCardPoc Key Management Certificate"
        wrapKeyItem.label = "WatchUnlock Key Management Key"
        wrapKeyItem.canSign = false
        wrapKeyItem.canDecrypt = true
        wrapKeyItem.canPerformKeyExchange = true
        wrapKeyItem.isSuitableForLogin = false
        wrapKeyItem.constraints = [
            NSNumber(value: TKTokenOperation.signData.rawValue): false,
            NSNumber(value: TKTokenOperation.decryptData.rawValue): true,
            NSNumber(value: TKTokenOperation.performKeyExchange.rawValue): true,
        ]

        tokenConfig.keychainItems = [certItem, keyItem, wrapCertItem, wrapKeyItem]

        // Hand the (POC-only, software) private key to the sandboxed extension
        // through the token configuration itself, so no shared file or app-group
        // container is needed. The real product stores nothing here: the watch
        // holds the key. In `useAgent` mode the keys are NOT placed in the
        // configuration (the Agent loads them from disk itself), so the
        // extension holds no private material.
        var config: [String: Any] = [:]
        if useWatch {
            // The watch holds the private keys. Nothing secret goes into
            // configurationData; the Agent forwards sign/ECDH over BLE.
            config[TokenConstants.configKeyUseWatch] = true
        } else if useAgent {
            config[TokenConstants.configKeyUseAgent] = true
        } else {
            let keys: [String: Data] = [
                TokenConstants.keyObjectID: try Data(contentsOf: try KeyStore.privateKeyURL()),
                TokenConstants.wrapKeyObjectID: try Data(contentsOf: try KeyStore.wrapKeyURL()),
            ]
            config["keys"] = keys
            if delayMs > 0 { config["delayMs"] = delayMs }
        }
        tokenConfig.configurationData = try PropertyListSerialization.data(fromPropertyList: config, format: .binary, options: 0)
    }

    /// True if ctkd currently has a configuration for our token instance.
    static func isRegistered() -> Bool {
        let configs = TKTokenDriver.Configuration.driverConfigurations
        return configs[TokenConstants.classID]?.tokenConfigurations[TokenConstants.instanceID] != nil
    }

    /// Removes this token's configuration. Does nothing if it is not present.
    static func remove() {
        let configs = TKTokenDriver.Configuration.driverConfigurations
        guard let driverConfig = configs[TokenConstants.classID] else { return }
        driverConfig.removeTokenConfiguration(for: TokenConstants.instanceID)
    }
}
