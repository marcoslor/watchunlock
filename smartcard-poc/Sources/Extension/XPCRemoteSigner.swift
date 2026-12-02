import Foundation
import Security
import os

private let log = Logger(subsystem: TokenConstants.logSubsystem, category: "xpc")

/// A `RemoteSigner` that forwards every operation over XPC to the Agent
/// (a LaunchAgent in the user session). The extension holds no private key;
/// the Agent does the crypto (today with the same software keys, later on the
/// watch).
///
/// This is the R2 experiment: can a sandboxed token extension reach a user
/// agent through a Mach service, and how much does the hop cost?
final class XPCRemoteSigner: RemoteSigner {
    private let objectID: String
    private let serviceName: String

    /// The requirement the agent must satisfy (UNLOCK-19). Nil when this
    /// extension is signed ad hoc, in which case no connection is made at all.
    private let agentRequirement: String?

    init(objectID: String, serviceName: String) {
        self.objectID = objectID
        self.serviceName = serviceName
        if let ownLeaf = XPCPeerPolicy.ownLeafCertificateSHA1() {
            self.agentRequirement = XPCPeerPolicy.requirement(peerIdentifier: XPCPeerIdentifier.agent,
                                                              leafCertificateSHA1: ownLeaf)
        } else {
            self.agentRequirement = nil
        }
    }

    /// Synchronously invokes a reply-block XPC method and returns its Data.
    /// The `RemoteSigner` protocol is synchronous, so we bridge with a
    /// semaphore (token callbacks run on ctkd's dispatch queue, not the main
    /// thread, so blocking is acceptable).
    private func call(_ invoke: @escaping (SmartCardAgentProtocol,
                                           @escaping (Data?, String?) -> Void) -> Void) throws -> Data {
        guard let agentRequirement else {
            // No certificate in our own signature: never connect (UNLOCK-19).
            throw NSError(domain: "XPCRemoteSigner", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "xpc:token-unsigned"])
        }
        let connection = NSXPCConnection(machServiceName: serviceName)
        connection.remoteObjectInterface = NSXPCInterface(with: SmartCardAgentProtocol.self)
        // Set before resume(): an untrusted agent never receives a message.
        connection.setCodeSigningRequirement(agentRequirement)
        connection.resume()
        defer { connection.invalidate() }

        let sem = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var finished = false
        var result: Data?
        var errMsg: String?

        func complete(data: Data?, error: String?) {
            lock.lock()
            let shouldSignal = !finished
            finished = true
            if result == nil { result = data }
            if errMsg == nil { errMsg = error }
            lock.unlock()
            if shouldSignal { sem.signal() }
        }

        let remote = connection.remoteObjectProxyWithErrorHandler { err in
            let errCode = (err as NSError).code
            log.error("XPC proxy error code=\(errCode, privacy: .public)")
            complete(data: nil, error: "xpc:agent-unreachable")
        } as! SmartCardAgentProtocol // unrecoverable: remoteObjectInterface is SmartCardAgentProtocol

        invoke(remote) { data, msg in
            complete(data: data, error: msg)
        }
        _ = sem.wait(timeout: .now() + 15)
        if let errMsg {
            throw NSError(domain: "XPCRemoteSigner", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: errMsg])
        }
        guard let result else {
            throw NSError(domain: "XPCRemoteSigner", code: -3,
                          userInfo: [NSLocalizedDescriptionKey: "no result from agent"])
        }
        return result
    }

    func sign(_ data: Data, algorithm: SecKeyAlgorithm) throws -> Data {
        try call { remote, reply in
            remote.sign(keyObjectID: self.objectID, data: data, algorithm: algorithm.rawValue as String, withReply: reply)
        }
    }

    func decrypt(_ data: Data, algorithm: SecKeyAlgorithm) throws -> Data {
        try call { remote, reply in
            remote.decrypt(keyObjectID: self.objectID, data: data, algorithm: algorithm.rawValue as String, withReply: reply)
        }
    }

    func keyExchange(peerPublicKey: Data, algorithm: SecKeyAlgorithm,
                     requestedSize: Int, sharedInfo: Data?) throws -> Data {
        try call { remote, reply in
            remote.keyExchange(keyObjectID: self.objectID, peerPublicKey: peerPublicKey,
                               algorithm: algorithm.rawValue as String, requestedSize: requestedSize,
                               sharedInfo: sharedInfo, withReply: reply)
        }
    }
}
