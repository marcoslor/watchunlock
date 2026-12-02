import Foundation
import Security
import ObjectiveC

// K2 proof for UNLOCK-18, -19 and -20. Pure policy checks plus the runtime
// shape of the exported XPC protocol; no keys, no XPC connection, no devices.

var passed = 0

func check(_ condition: Bool, _ label: String) {
    if condition {
        passed += 1
        print("ok - " + label)
    } else {
        FileHandle.standardError.write("FAIL: \(label)\n".data(using: .utf8)!)
        exit(1)
    }
}

// MARK: - requirement(...)

let knownHash = Data([
    0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99,
    0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x10, 0x20, 0x30, 0x40,
])
let hex = "00112233445566778899aabbccddeeff10203040"
let expectedRequirement = "identifier \"io.github.marcoslor.watchunlock.token\" and certificate leaf = H\"\(hex)\""

let exact = XPCPeerPolicy.requirement(peerIdentifier: XPCPeerIdentifier.token,
                                      leafCertificateSHA1: knownHash)
check(exact == expectedRequirement, "requirement is the exact expected string")

if let requirement = exact {
    var parsed: SecRequirement?
    let status = SecRequirementCreateWithString(requirement as CFString,
                                                SecCSFlags(rawValue: 0), &parsed)
    check(status == errSecSuccess && parsed != nil,
          "requirement parses with SecRequirementCreateWithString")
} else {
    check(false, "requirement parses with SecRequirementCreateWithString")
}

check(XPCPeerPolicy.requirement(peerIdentifier: XPCPeerIdentifier.token,
                                leafCertificateSHA1: nil) == nil,
      "nil hash (ad hoc signer) gives no requirement")
check(XPCPeerPolicy.requirement(peerIdentifier: XPCPeerIdentifier.token,
                                leafCertificateSHA1: Data(repeating: 0, count: 19)) == nil,
      "19-byte hash gives no requirement")

for bad in ["", "io.github.marcoslor.\"token\"", "io.github.marcoslor.token extra", "io.github.marcoslor\\token"] {
    check(XPCPeerPolicy.requirement(peerIdentifier: bad, leafCertificateSHA1: knownHash) == nil,
          "unsafe identifier is refused (\(bad.debugDescription))")
}

// MARK: - UNLOCK-18, -19: ad hoc builds pin code hashes

let cdhashHex = "0123456789abcdef0123456789abcdef01234567"
let cdhashBytes = XPCPeerPolicy.cdhash(fromHex: cdhashHex)
check(cdhashBytes?.count == 20, "40 hex digits parse to a 20-byte cdhash")
check(XPCPeerPolicy.cdhash(fromHex: cdhashHex.uppercased()) == cdhashBytes,
      "upper-case hex parses to the same cdhash")
for bad in [nil, "", "0123", cdhashHex + "0", String(cdhashHex.dropLast()),
            "g123456789abcdef0123456789abcdef01234567",
            " 123456789abcdef0123456789abcdef01234567",
            "0123456789abcdef0123456789abcdef0123456\"", "0x23456789abcdef0123456789abcdef01234567"] as [String?] {
    check(XPCPeerPolicy.cdhash(fromHex: bad) == nil, "bad pinned hash is refused (\(String(describing: bad).debugDescription))")
}

let expectedCDHashRequirement = "identifier \"io.github.marcoslor.watchunlock.token\" and cdhash H\"\(cdhashHex)\""
let cdReq = XPCPeerPolicy.requirement(peerIdentifier: XPCPeerIdentifier.token, cdhash: cdhashBytes)
check(cdReq == expectedCDHashRequirement, "cdhash requirement is the exact expected string")
if let cdReq {
    var parsed: SecRequirement?
    check(SecRequirementCreateWithString(cdReq as CFString, SecCSFlags(rawValue: 0), &parsed) == errSecSuccess,
          "cdhash requirement parses with SecRequirementCreateWithString")
}
check(XPCPeerPolicy.requirement(peerIdentifier: XPCPeerIdentifier.token, cdhash: nil) == nil,
      "no cdhash gives no requirement")
check(XPCPeerPolicy.requirement(peerIdentifier: XPCPeerIdentifier.token, cdhash: Data(count: 32)) == nil,
      "a 32-byte cdhash gives no requirement")
check(XPCPeerPolicy.requirement(peerIdentifier: "bad \"id\"", cdhash: cdhashBytes) == nil,
      "unsafe identifier is refused for a cdhash requirement")

// The agent's choice (UNLOCK-18).
check(XPCPeerPolicy.tokenRequirement(ownLeafCertificateSHA1: knownHash, pinnedTokenHash: cdhashHex) == expectedRequirement,
      "certificate agent keeps the leaf requirement even with a pin")
check(XPCPeerPolicy.tokenRequirement(ownLeafCertificateSHA1: knownHash, pinnedTokenHash: nil) == expectedRequirement,
      "certificate agent without a pin uses the leaf requirement")
check(XPCPeerPolicy.tokenRequirement(ownLeafCertificateSHA1: nil, pinnedTokenHash: cdhashHex) == expectedCDHashRequirement,
      "ad hoc agent with a valid pin requires the token's cdhash")
check(XPCPeerPolicy.tokenRequirement(ownLeafCertificateSHA1: nil, pinnedTokenHash: nil) == nil,
      "ad hoc agent with no pin accepts nothing")
check(XPCPeerPolicy.tokenRequirement(ownLeafCertificateSHA1: nil, pinnedTokenHash: "not-a-hash") == nil,
      "ad hoc agent with a malformed pin accepts nothing")
check(XPCPeerPolicy.tokenRequirement(ownLeafCertificateSHA1: Data(count: 19), pinnedTokenHash: nil) == nil,
      "bad leaf hash and no pin accepts nothing")

// The token's choice (UNLOCK-19).
let tokenHash = cdhashBytes!
let agentHashHex = "fedcba9876543210fedcba9876543210fedcba98"
let agentHash = XPCPeerPolicy.cdhash(fromHex: agentHashHex)!
let expectedAgentLeaf = "identifier \"io.github.marcoslor.watchunlock\" and certificate leaf = H\"\(hex)\""
let expectedAgentCD = "identifier \"io.github.marcoslor.watchunlock\" and cdhash H\"\(agentHashHex)\""
check(XPCPeerPolicy.agentRequirement(ownLeafCertificateSHA1: knownHash, ownCDHash: tokenHash,
                                     agentCDHash: agentHash, agentPinnedTokenHash: cdhashHex) == expectedAgentLeaf,
      "certificate token keeps the leaf requirement")
check(XPCPeerPolicy.agentRequirement(ownLeafCertificateSHA1: knownHash, ownCDHash: nil,
                                     agentCDHash: nil, agentPinnedTokenHash: nil) == expectedAgentLeaf,
      "certificate token needs no agent bundle")
check(XPCPeerPolicy.agentRequirement(ownLeafCertificateSHA1: nil, ownCDHash: tokenHash,
                                     agentCDHash: agentHash, agentPinnedTokenHash: cdhashHex) == expectedAgentCD,
      "ad hoc token requires the validated agent's cdhash when the agent pins this token")
check(XPCPeerPolicy.agentRequirement(ownLeafCertificateSHA1: nil, ownCDHash: tokenHash,
                                     agentCDHash: agentHash, agentPinnedTokenHash: cdhashHex.uppercased()) == expectedAgentCD,
      "pin comparison ignores hex case")
check(XPCPeerPolicy.agentRequirement(ownLeafCertificateSHA1: nil, ownCDHash: tokenHash,
                                     agentCDHash: agentHash, agentPinnedTokenHash: agentHashHex) == nil,
      "ad hoc token refuses an agent pinned to another token")
check(XPCPeerPolicy.agentRequirement(ownLeafCertificateSHA1: nil, ownCDHash: tokenHash,
                                     agentCDHash: agentHash, agentPinnedTokenHash: nil) == nil,
      "ad hoc token refuses an agent with no pin")
check(XPCPeerPolicy.agentRequirement(ownLeafCertificateSHA1: nil, ownCDHash: tokenHash,
                                     agentCDHash: nil, agentPinnedTokenHash: cdhashHex) == nil,
      "ad hoc token refuses when the agent bundle did not validate")
check(XPCPeerPolicy.agentRequirement(ownLeafCertificateSHA1: nil, ownCDHash: nil,
                                     agentCDHash: agentHash, agentPinnedTokenHash: cdhashHex) == nil,
      "ad hoc token without its own cdhash refuses")

// Where the token looks for the agent (MAC-21: the agent is the app's own
// executable, run as `WatchUnlock --agent`, so macOS lists one program).
check(XPCPeerIdentifier.agent == "io.github.marcoslor.watchunlock",
      "MAC-21: the agent's signing identifier is the app's")
let appex = URL(fileURLWithPath: "/Applications/WatchUnlock.app/Contents/PlugIns/WatchUnlockToken.appex")
check(XPCPeerPolicy.agentBundleURL(tokenBundleURL: appex)?.path == "/Applications/WatchUnlock.app",
      "MAC-21: the agent is the token's own containing app")
check(XPCPeerPolicy.agentBundleURL(tokenBundleURL: URL(fileURLWithPath: "/Applications/WatchUnlock.app/Contents/PlugIns/WatchUnlockToken.appex/")) != nil,
      "a trailing slash on the token path is fine")
for odd in ["/tmp/WatchUnlockToken.appex", "/Applications/WatchUnlock.app/Contents/Other/WatchUnlockToken.appex",
            "/Applications/WatchUnlock/Contents/PlugIns/WatchUnlockToken.appex",
            "/Applications/WatchUnlock.app/Stuff/PlugIns/WatchUnlockToken.appex",
            "/Applications/WatchUnlock.app/Contents/PlugIns/WatchUnlockToken.bundle"] {
    check(XPCPeerPolicy.agentBundleURL(tokenBundleURL: URL(fileURLWithPath: odd)) == nil,
          "token outside an app's PlugIns finds no agent (\(odd))")
}

// MARK: - UNLOCK-20: the exported interface

/// Required *and* optional instance methods of an ObjC protocol, by selector.
func instanceSelectors(of proto: Protocol) -> Set<String> {
    var names = Set<String>()
    for isRequired in [true, false] {
        var count: UInt32 = 0
        guard let list = protocol_copyMethodDescriptionList(proto, isRequired, true, &count) else {
            continue
        }
        for i in 0..<Int(count) {
            if let selector = list[i].name {
                names.insert(NSStringFromSelector(selector))
            }
        }
        free(list)
    }
    return names
}

let actualSelectors = instanceSelectors(of: SmartCardAgentProtocol.self as Protocol)
// Swift's ObjC selector for `foo(bar:…)` is `fooWithBar:…`.
let expectedSelectors: Set<String> = [
    "pingWithReply:",
    "publicKeyWithKeyObjectID:withReply:",
    "signWithKeyObjectID:data:algorithm:withReply:",
    "decryptWithKeyObjectID:data:algorithm:withReply:",
    "keyExchangeWithKeyObjectID:peerPublicKey:algorithm:requestedSize:sharedInfo:withReply:",
]
check(actualSelectors == expectedSelectors,
      "XPC interface has exactly five methods (got \(actualSelectors.sorted()))")

// MARK: - own signature

// swiftc links this check binary with an ad-hoc signature: no certificate, so
// an ad-hoc agent can never build a requirement and refuses every caller.
check(XPCPeerPolicy.ownLeafCertificateSHA1() == nil,
      "ad-hoc signed binary has no leaf certificate hash")
check(XPCPeerPolicy.ownCDHash()?.count == 20,
      "ad-hoc signed binary has its own 20-byte cdhash")
// Not a bundle, so no pin: an agent built like this accepts nothing (UNLOCK-18).
check(XPCPeerPolicy.ownPinnedTokenHash() == nil, "unbundled binary has no pinned token hash")
check(XPCPeerPolicy.tokenRequirement(ownLeafCertificateSHA1: XPCPeerPolicy.ownLeafCertificateSHA1(),
                                     pinnedTokenHash: XPCPeerPolicy.ownPinnedTokenHash()) == nil,
      "ad hoc binary with neither certificate nor pin builds no requirement")

// MARK: - a real ad hoc agent bundle (built by run-xpc-check.sh)

// argv: <signed agent bundle> <its CDHash from codesign> <pin written in it>
//       <tampered bundle> <bundle signed with another identifier>
let args = CommandLine.arguments
if args.count == 6 {
    let signed = XPCPeerPolicy.validatedAgentIdentity(at: URL(fileURLWithPath: args[1]))
    check(signed?.cdhash == XPCPeerPolicy.cdhash(fromHex: args[2]),
          "validated agent bundle's cdhash equals codesign's CDHash")
    check(signed?.pinnedTokenHash == args[3], "validated agent bundle's sealed pin is read")
    check(XPCPeerPolicy.validatedAgentIdentity(at: URL(fileURLWithPath: args[4])) == nil,
          "an agent bundle whose Info.plist changed after signing is refused")
    check(XPCPeerPolicy.validatedAgentIdentity(at: URL(fileURLWithPath: args[5])) == nil,
          "an agent bundle signed with another identifier is refused")
    check(XPCPeerPolicy.validatedAgentIdentity(at: URL(fileURLWithPath: args[1] + "-missing")) == nil,
          "a missing agent bundle is refused")
} else {
    check(false, "run-xpc-check.sh passes a signed agent bundle")
}

print("PASS: " + String(passed) + " checks")
