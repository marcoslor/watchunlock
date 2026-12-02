import Foundation

// AgentProbe — calls the running WatchUnlockAgent over its Mach service.
//
// Ping only: the agent's XPC interface offers no probe or test method
// (UNLOCK-20). The agent refuses this CLI unless it is signed by the agent's
// certificate with the token extension's identifier (UNLOCK-18).
//
// Usage: AgentProbe

let serviceName = "group.io.github.marcoslor.watchunlock.agent"
let conn = NSXPCConnection(machServiceName: serviceName)
conn.remoteObjectInterface = NSXPCInterface(with: SmartCardAgentProtocol.self)
conn.resume()
let proxy = conn.remoteObjectProxyWithErrorHandler { err in
    print("XPC error: \(err)")
    exit(1)
} as! SmartCardAgentProtocol

let sem = DispatchSemaphore(value: 0)
proxy.ping { r in print("ping: \(r)"); sem.signal() }
if sem.wait(timeout: .now() + 10) == .timedOut { print("ping timed out"); exit(1) }

conn.invalidate()
print("DONE")
