import CryptoTokenKit
import os

private let log = Logger(subsystem: TokenConstants.logSubsystem, category: "token")

/// The token instance. A session loads the private key from shared storage and
/// builds the `RemoteSigner` seam. In the real product this builds the
/// Bluetooth-backed signer instead (the key never lives on the Mac).
final class Token: TKToken, TKTokenDelegate {

    private let keyData: Data?

    init(tokenDriver: TKTokenDriver, instanceID: TKToken.InstanceID, keyData: Data?) {
        self.keyData = keyData
        super.init(tokenDriver: tokenDriver, instanceID: instanceID)
        self.delegate = self
        log.info("Token init instanceID=\(instanceID, privacy: .public)")
    }

    func createSession(_ token: TKToken) throws -> TKTokenSession {
        log.info("createSession")
        guard let keyData else {
            log.error("createSession: token configuration has no key data; re-register from the host app")
            throw NSError(domain: TKErrorDomain, code: TKError.Code.corruptedData.rawValue)
        }
        let delayMs = try Self.parseDelayMs(from: keyData)
        let useAgent = try Self.parseUseAgent(from: keyData)
        let useWatch = try Self.parseUseWatch(from: keyData)

        var signers: [String: RemoteSigner] = [:]
        if useAgent || useWatch {
            // R2/R3: forward every operation to the Agent over XPC. In watch
            // mode the Agent forwards on to the watch over BLE; the extension
            // holds no key in either case.
            log.info("createSession: routing through Agent (\(TokenConstants.agentMachServiceName, privacy: .public)) useWatch=\(useWatch, privacy: .public)")
            for objectID in [TokenConstants.keyObjectID, TokenConstants.wrapKeyObjectID] {
                signers[objectID] = XPCRemoteSigner(objectID: objectID,
                                                    serviceName: TokenConstants.agentMachServiceName)
            }
        } else {
            guard let dict = try Self.parseKeys(from: keyData) else {
                throw NSError(domain: TKErrorDomain, code: TKError.Code.corruptedData.rawValue)
            }
            for (objectID, der) in dict {
                signers[objectID] = LocalSigner(privateKey: try KeyStore.privateKey(from: der), delayMs: delayMs)
            }
        }
        return TokenSession(token: token, signers: signers)
    }

    /// The configuration data is a plist with these top-level keys:
    ///   - `keys`:    [String: Data] objectID -> DER private key (local mode)
    ///   - `delayMs`: Int (optional) artificial per-op latency for R1
    ///   - `useAgent`: Bool (optional) route through the Agent over XPC (R2)
    /// Older configurations (pre-R1) were a bare `[String: Data]` plist; keep
    /// reading those too.
    private static func parseKeys(from data: Data) throws -> [String: Data]? {
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        if let dict = plist as? [String: Data] { return dict }                       // legacy
        if let wrapper = plist as? [String: Any], let dict = wrapper["keys"] as? [String: Data] { return dict }
        return nil
    }

    private static func parseDelayMs(from data: Data) throws -> Int {
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let wrapper = plist as? [String: Any], let n = wrapper["delayMs"] as? Int else { return 0 }
        return n
    }

    private static func parseUseAgent(from data: Data) throws -> Bool {
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let wrapper = plist as? [String: Any] else { return false }
        return (wrapper[TokenConstants.configKeyUseAgent] as? Bool) ?? false
    }

    private static func parseUseWatch(from data: Data) throws -> Bool {
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let wrapper = plist as? [String: Any] else { return false }
        return (wrapper[TokenConstants.configKeyUseWatch] as? Bool) ?? false
    }

    func token(_ token: TKToken, terminateSession session: TKTokenSession) {
        log.info("terminateSession")
    }
}
