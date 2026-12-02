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

print("PASS: " + String(passed) + " checks")
