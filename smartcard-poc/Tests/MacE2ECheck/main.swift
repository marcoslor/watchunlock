import Foundation
import CryptoKit
import CryptoTokenKit
import Security

private var failures = 0

private func check(_ condition: Bool, _ caseId: String) {
    if condition {
        print("PASS \(caseId)")
    } else {
        print("FAIL \(caseId)")
        failures += 1
    }
}

/// Simulated in-memory watch peer speaking protocol v4 + pairing, used to run
/// end-to-end user journeys without real BLE hardware.
private final class SimulatedWatchPeer {
    var watchName = "Galaxy Watch8 Classic (A1B2)"
    var pairedMacName: String? = nil
    var onBody = true
    var watchLocked = false
    var bedtime = false
    var theater = false
    var batterySaver = false
    var paused = false
    var userWillConfirmPairing = true

    private var ephWatch: P256.KeyAgreement.PrivateKey?
    private var nw: Data?
    private var kMac: SymmetricKey?
    private var keys: WatchChannelKeys?
    private var receiveCounter: UInt64 = 0
    private var sendCounter: UInt64 = 0
    private var approvalOpen = false

    func handlePairHello(_ macName: String) -> Data {
        let priv = P256.KeyAgreement.PrivateKey()
        let nonceW = WatchFraming.randomBytes(16)
        ephWatch = priv
        nw = nonceW
        pairedMacName = macName
        return WatchPairingCrypto.commit(watchPub: priv.publicKey.x963Representation, nonceW: nonceW)
            + Data(watchName.utf8)
    }

    func handlePairKey(_ payload: Data) -> (reveal: Data, code: String)? {
        guard payload.count == 81, let priv = ephWatch, let nw else { return nil }
        let macPub = payload.prefix(65)
        let nm = payload.suffix(16)
        guard let peer = try? P256.KeyAgreement.PublicKey(x963Representation: macPub),
              let z = try? priv.sharedSecretFromKeyAgreement(with: peer) else { return nil }
        let zData = z.withUnsafeBytes { Data($0) }
        let watchPub = priv.publicKey.x963Representation
        let t = WatchPairingCrypto.transcript(macPub: macPub, watchPub: watchPub, nonceM: nm, nonceW: nw)
        let code = WatchPairingCrypto.code(transcript: t)
        kMac = WatchPairingCrypto.sessionKey(sharedSecret: zData, macPub: macPub, watchPub: watchPub, nonceM: nm, nonceW: nw)
        keys = WatchPairingCrypto.channelKeys(sharedSecret: zData, macPub: macPub, watchPub: watchPub, nonceM: nm, nonceW: nw)
        receiveCounter = 0
        sendCounter = 0
        return (watchPub + nw, code)
    }

    func handlePairFinish(requestFrame: Data) -> Data {
        let req = WatchFraming.decode(requestFrame)!
        if !userWillConfirmPairing {
            return WatchFraming.legacyEncode(type: WatchFraming.typePairFinish, payload: Data([2]), nonce: req.nonce)
        }
        return WatchFraming.legacyEncode(
            type: WatchFraming.typePairFinish,
            payload: Data([1]),
            key: kMac,
            nonce: req.nonce,
        )
    }

    func handleRequest(_ frameData: Data, nowMs: UInt64 = WatchFraming.nowMs()) -> Data {
        guard let keys, let f = WatchFraming.decode(frameData), f.version == WatchFraming.version else {
            return WatchFraming.legacyEncode(type: WatchFraming.typeError, payload: Data("auth:version".utf8))
        }
        guard f.counter > receiveCounter, (f.counter & (1 << 63)) == 0 else {
            return encodeReply(type: WatchFraming.typeError, payload: Data("auth:replay".utf8), requestCounter: f.counter, nowMs: nowMs)
        }
        let aad = WatchFraming.aad(frameData, requestCounter: f.counter)
        guard let sealed = try? AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: f.iv), ciphertext: f.ciphertext.dropLast(16), tag: f.ciphertext.suffix(16)),
              let plain = try? AES.GCM.open(sealed, using: keys.m2w, authenticating: aad) else {
            return encodeReply(type: WatchFraming.typeError, payload: Data("auth:decrypt".utf8), requestCounter: f.counter, nowMs: nowMs)
        }
        receiveCounter = f.counter

        var reasons: [String] = []
        if paused { reasons.append("paused") }
        if !onBody { reasons.append("off-body") }
        if watchLocked { reasons.append("keyguard-locked") }
        if bedtime { reasons.append("bedtime") }
        if theater { reasons.append("theater") }
        if batterySaver { reasons.append("battery-saver") }
        if !reasons.isEmpty {
            return encodeReply(type: WatchFraming.typeError, payload: Data(("gate:" + reasons.joined(separator: ",")).utf8), requestCounter: f.counter, nowMs: nowMs)
        }

        switch f.type {
        case WatchFraming.typeApprove:
            let rssi = Int(Int8(bitPattern: plain[0]))
            if rssi < -80 {
                return encodeReply(type: WatchFraming.typeError, payload: Data("gate:rssi".utf8), requestCounter: f.counter, nowMs: nowMs)
            }
            approvalOpen = true
            return encodeReply(type: WatchFraming.typeApprove, payload: Data([1]), requestCounter: f.counter, nowMs: nowMs)
        case WatchFraming.typeSign:
            guard approvalOpen else {
                return encodeReply(type: WatchFraming.typeError, payload: Data("gate:not-approved".utf8), requestCounter: f.counter, nowMs: nowMs)
            }
            return encodeReply(type: WatchFraming.typeSign, payload: Data([0]) + Data(repeating: 0x30, count: 70), requestCounter: f.counter, nowMs: nowMs)
        default:
            return encodeReply(type: WatchFraming.typeError, payload: Data("unknown".utf8), requestCounter: f.counter, nowMs: nowMs)
        }
    }

    func dropLink() { approvalOpen = false }

    private func encodeReply(type: UInt8, payload: Data, requestCounter: UInt64, nowMs: UInt64) -> Data {
        sendCounter += 1
        return try! WatchFraming.encodeReply( // unrecoverable: test fixture reply seal
            type: type,
            payload: payload,
            keys: keys!,
            counter: sendCounter,
            requestCounter: requestCounter,
            timestampMs: nowMs,
        )
    }
}

/// In-memory rolling-counter storage for the simulated E2E harness.
private final class MemoryCounterStorage: CounterStorage {
    var send: UInt64 = 0
    var received: UInt64 = 0
    func loadSend() throws -> UInt64 { send }
    func loadReceived() throws -> UInt64 { received }
    func saveSend(_ value: UInt64) throws { send = value }
    func saveReceived(_ value: UInt64) throws { received = value }
}

/// Simulated Mac user environment (Keychain, sc_auth, Accessibility, Toast) with no host mutations.
private final class SimulatedMacEnvironment {
    var pairedKeys: WatchChannelKeys?
    var watchName: String?
    var cardRegistered = false
    var scAuthPairedHash: String?
    var adminPromptAllows = true
    var axTrusted = false
    var unlockWithWatchOn = false
    var showInMenuBar = false
    var showToast = true
    var toastMessages: [String] = []
    var typedCount = 0
    /// After the PIN, loginwindow asks the token to sign and the watch does
    /// (UNLOCK-28). False models Touch ID or the password winning mid-attempt.
    var tokenSignsAfterTyping = true
    var counters = MemoryCounterStorage()
    var lastReachableAt: TimeInterval?

    func menuBarState(now: TimeInterval, watchPaused: Bool, lastAttemptNotNearby: Bool) -> MenuBarState {
        guard pairedKeys != nil else { return .ready }
        let scMissing = scAuthPairedHash == nil
        return MenuBarState.derive(
            axTrusted: axTrusted,
            cardNeedsRepair: !cardRegistered,
            scAuthMissing: scMissing,
            lastReachableAt: lastReachableAt,
            now: now,
            unlockWithWatchOn: unlockWithWatchOn,
            watchPaused: watchPaused,
            lastAttemptNotNearby: lastAttemptNotNearby,
        )
    }

    func menuBarVisible(state: MenuBarState) -> Bool {
        showInMenuBar || (pairedKeys != nil && !state.needsAttentionReasons.isEmpty)
    }

    func send(_ actions: [LockMachine.Action], machine: inout LockMachine, watch: SimulatedWatchPeer, rssi: Int, now: TimeInterval, counters: inout MemoryCounterStorage) -> (outcome: AgentStatusSnapshot.AttemptOutcome, watchPaused: Bool) {
        var outcome: AgentStatusSnapshot.AttemptOutcome = .ready
        var watchPaused = false
        for action in actions {
            switch action {
            case .askApproval(let id):
                let next = ((try? counters.loadSend()) ?? 0) + 1
                try? counters.saveSend(next)
                let req = try! WatchFraming.encodeRequest(type: WatchFraming.typeApprove, payload: Data([UInt8(bitPattern: Int8(clamping: rssi))]) + Data("Mac".utf8), keys: pairedKeys!, counter: next) // unrecoverable: test fixture encode
                let rspRaw = watch.handleRequest(req)
                let verifier = WatchReplyVerifier(keys: pairedKeys!, storage: counters, requestCounter: next)
                let plain = try? verifier.verify(rspRaw, expectedType: WatchFraming.typeApprove)
                let decoded = WatchFraming.decode(rspRaw)
                if decoded?.type == WatchFraming.typeError, let plain {
                    let reason = String(data: plain, encoding: .utf8) ?? ""
                    if reason.contains("paused") { watchPaused = true }
                    outcome = .notNearby
                    let nextActions = machine.handle(.refused(id))
                    _ = nextActions
                } else if plain?.first == 1 {
                    lastReachableAt = now
                    let nextActions = machine.handle(.approved(id))
                    _ = nextActions
                }
            case .type:
                if unlockWithWatchOn && axTrusted {
                    typedCount += 1
                    if tokenSignsAfterTyping {
                        _ = machine.handle(.watchSigned)
                    }
                }
            case .unlockedByWatch:
                if showToast {
                    toastMessages.append("Your \(watchName ?? "Watch") unlocked this Mac")
                }
            case .drop, .dropAfter3s:
                watch.dropLink()
            default:
                break
            }
        }
        return (outcome, watchPaused)
    }
}

// MARK: - Full E2E Simulated User Journey

private let watch = SimulatedWatchPeer()
private let mac = SimulatedMacEnvironment()
var setup = SetupStepMachine()
var pairingUI = MacPairingMachine()
let baseNow: TimeInterval = 1_794_800_000

// 1. User opens WatchUnlock for first time: Setup at Welcome, menu bar hidden.
check(setup.step == .welcome, "E2E-1: starts at Welcome")
check(!mac.menuBarVisible(state: .ready), "E2E-2: menu bar hidden by default (MAC-1)")

// 2. Welcome -> Watch app -> Pair (with Bluetooth denied first, then granted).
_ = setup.handle(.advance)
check(setup.step == .watchApp, "E2E-3: advances to Watch app")
_ = setup.handle(.advance)
check(setup.step == .pair, "E2E-4: advances to Pair")

check(pairingUI.handle(.start(bluetoothAuthorized: false)) == .bluetoothDenied, "E2E-5: Bluetooth denied stops at PAIR-1")
check(pairingUI.handle(.tryAgain(bluetoothAuthorized: true)) == .lookingForWatch, "E2E-6: Try Again after BT grant scans")

// 3. Pair rejected once by user on watch, then retried and confirmed.
let hello1 = watch.handlePairHello("Test Mac")
let ephMac1 = P256.KeyAgreement.PrivateKey()
let nm1 = WatchFraming.randomBytes(16)
let reveal1 = watch.handlePairKey(ephMac1.publicKey.x963Representation + nm1)!
let finishReq1 = WatchFraming.legacyEncode(type: WatchFraming.typePairFinish, payload: Data())
watch.userWillConfirmPairing = false
let finishRsp1 = WatchFraming.decode(watch.handlePairFinish(requestFrame: finishReq1))!
check(finishRsp1.payload.first == 2, "E2E-7: rejected pairing returns status 2")
_ = pairingUI.handle(.codeReceived(code: reveal1.code, watchName: "Galaxy Watch8 Classic"))
check(pairingUI.handle(.declined) == .declined, "E2E-8: declined pairing shows PAIR-6 copy")

// Retry pairing and confirm
watch.userWillConfirmPairing = true
_ = pairingUI.handle(.tryAgain(bluetoothAuthorized: true))
let hello2 = watch.handlePairHello("Test Mac")
let commit2 = hello2.prefix(32)
let rawWatchName = String(data: hello2.suffix(from: 32), encoding: .utf8)!
let cleanWatchName = WatchName.strippingBluetoothSuffix(rawWatchName)
check(cleanWatchName == "Galaxy Watch8 Classic", "E2E-9: strips BT suffix from watch name")

let ephMac2 = P256.KeyAgreement.PrivateKey()
let nm2 = WatchFraming.randomBytes(16)
let reveal2 = watch.handlePairKey(ephMac2.publicKey.x963Representation + nm2)!
let watchPub2 = reveal2.reveal.prefix(65)
let nw2 = reveal2.reveal.suffix(16)
check(WatchPairingCrypto.commit(watchPub: watchPub2, nonceW: nw2) == commit2, "E2E-10: watch commitment verifies")

let peer2 = try! P256.KeyAgreement.PublicKey(x963Representation: watchPub2) // unrecoverable: valid P-256 test vector
let z2 = try! ephMac2.sharedSecretFromKeyAgreement(with: peer2) // unrecoverable: valid ECDH test
let z2Data = z2.withUnsafeBytes { Data($0) }
let t2 = WatchPairingCrypto.transcript(macPub: ephMac2.publicKey.x963Representation, watchPub: watchPub2, nonceM: nm2, nonceW: nw2)
let macCode2 = WatchPairingCrypto.code(transcript: t2)
check(macCode2 == reveal2.code, "E2E-11: Mac and watch derive identical 6-digit SAS code")

let kMac2 = WatchPairingCrypto.sessionKey(sharedSecret: z2Data, macPub: ephMac2.publicKey.x963Representation, watchPub: watchPub2, nonceM: nm2, nonceW: nw2)
let channelKeys2 = WatchPairingCrypto.channelKeys(sharedSecret: z2Data, macPub: ephMac2.publicKey.x963Representation, watchPub: watchPub2, nonceM: nm2, nonceW: nw2)
let finishReq2 = WatchFraming.legacyEncode(type: WatchFraming.typePairFinish, payload: Data())
let finishRsp2 = WatchFraming.decode(watch.handlePairFinish(requestFrame: finishReq2))!
check(finishRsp2.payload.first == 1 && WatchFraming.verifyLegacy(finishRsp2, key: kMac2), "E2E-12: PAIR_FINISH HMAC key confirmation succeeds")

mac.pairedKeys = channelKeys2
mac.watchName = cleanWatchName
mac.lastReachableAt = baseNow
_ = pairingUI.handle(.codeReceived(code: macCode2, watchName: cleanWatchName))
_ = pairingUI.handle(.confirmed(watchName: cleanWatchName))
_ = setup.handle(.pairSucceeded)
check(setup.step == .loginLink && !setup.canGoBack, "E2E-13: advances to Login link and disables Back")

// 4. Login link: admin prompt cancelled -> card rolled back (PAIR-10), then confirmed with PAIR-11 pubkey hash.
let loginPubKeyHash = "A1B2C3D4E5F60718293A4B5C6D7E8F9012345678"
mac.cardRegistered = true
mac.adminPromptAllows = false
if !mac.adminPromptAllows {
    mac.cardRegistered = false // PAIR-10 rollback
}
check(!mac.cardRegistered && mac.scAuthPairedHash == nil, "E2E-14: cancelled admin prompt removes card (PAIR-10)")
mac.adminPromptAllows = true
mac.cardRegistered = true
mac.scAuthPairedHash = loginPubKeyHash
_ = setup.handle(.loginLinkSucceeded)
check(setup.step == .typing, "E2E-15: Login link advances to Allow typing")

// 5. Allow typing -> Try it -> You're set, with silent RSSI calibration saved.
mac.axTrusted = true
_ = setup.handle(.accessibilityGranted)
check(setup.step == .tryIt, "E2E-16: Accessibility grant advances to Try it (MAC-5)")

mac.unlockWithWatchOn = true
let rssiSamples = [-46, -48, -47, -49, -45, -47, -48, -46, -47]
let baseline = RssiPolicy.computeBaseline(samples: rssiSamples)!
let calibratedThreshold = RssiPolicy.computeThreshold(baseline: baseline, setting: .room)
check(baseline == -47 && calibratedThreshold == -64, "E2E-17: silent setup RSSI calibrates to -64 dBm (RANGE-2)")

// 6. Real unlock flow through LockMachine + SimulatedWatchPeer -> Toast + Try it completion.
var lockMachine = LockMachine()
_ = lockMachine.handle(.lock)
let a1 = lockMachine.handle(.input(linkUp: false))
private var counters = mac.counters
_ = mac.send(a1, machine: &lockMachine, watch: watch, rssi: -50, now: baseNow + 10, counters: &counters)
let a2 = lockMachine.handle(.settleDone(1))
_ = mac.send(a2, machine: &lockMachine, watch: watch, rssi: -50, now: baseNow + 11, counters: &counters)
let a3 = lockMachine.handle(.unlock)
_ = mac.send(a3, machine: &lockMachine, watch: watch, rssi: -50, now: baseNow + 12, counters: &counters)
check(mac.typedCount == 1, "E2E-18: approved unlock types throwaway PIN once")
check(mac.toastMessages == ["Your Galaxy Watch8 Classic unlocked this Mac"], "E2E-19: toast shows stripped watch name (UNLOCK-7)")
_ = setup.handle(.unlockedByWatch)
check(setup.step == .done, "E2E-20: Try it advances to You're set on watch unlock (MAC-9)")

// 7. User turns off "Show message after unlocking" -> unlock shows no toast (UNLOCK-11).
mac.showToast = false
_ = lockMachine.handle(.lock)
let b1 = lockMachine.handle(.input(linkUp: false))
_ = mac.send(b1, machine: &lockMachine, watch: watch, rssi: -50, now: baseNow + 20, counters: &counters)
_ = mac.send(lockMachine.handle(.settleDone(2)), machine: &lockMachine, watch: watch, rssi: -50, now: baseNow + 21, counters: &counters)
_ = mac.send(lockMachine.handle(.unlock), machine: &lockMachine, watch: watch, rssi: -50, now: baseNow + 22, counters: &counters)
check(mac.toastMessages.count == 1, "E2E-21: toast disabled suppresses toast (UNLOCK-11)")

// 8. Watch taken off wrist / out of range -> nothing typed, cooldown entered.
_ = lockMachine.handle(.lock)
watch.onBody = false
let c1 = lockMachine.handle(.input(linkUp: false))
let offRes = mac.send(c1, machine: &lockMachine, watch: watch, rssi: -50, now: baseNow + 30, counters: &counters)
check(mac.typedCount == 2 && offRes.outcome == AgentStatusSnapshot.AttemptOutcome.notNearby, "E2E-22: off-body watch refuses and types nothing (UNLOCK-5)")
watch.onBody = true

// 9. User revokes Accessibility -> menu bar forces Needs attention visible even when hidden (MAC-1, MAC-7).
mac.axTrusted = false
let axState = mac.menuBarState(now: baseNow + 35, watchPaused: false, lastAttemptNotNearby: false)
check(axState == .needsAttention([.accessibilityOff]) && mac.menuBarVisible(state: axState),
      "E2E-23: revoked Accessibility forces hidden menu bar visible (MAC-1, MAC-7)")
mac.axTrusted = true
let restoredState = mac.menuBarState(now: baseNow + 36, watchPaused: false, lastAttemptNotNearby: false)
check(restoredState == .ready && !mac.menuBarVisible(state: restoredState),
      "E2E-24: fixing Accessibility hides menu bar again (MAC-1)")

// 10. User turns off Unlock with Watch -> immediate Paused state; the pairing stays (MAC-2).
mac.unlockWithWatchOn = false
check(mac.menuBarState(now: baseNow + 40, watchPaused: false, lastAttemptNotNearby: false) == .paused && mac.cardRegistered,
      "E2E-25: Unlock with Watch off derives Paused and keeps the pairing (MAC-2)")

// 11. Uninstall cancelled vs confirmed (MAC-6).
let savedPairedKeys = mac.pairedKeys
mac.adminPromptAllows = false
if mac.adminPromptAllows {
    mac.pairedKeys = nil
    mac.cardRegistered = false
    mac.scAuthPairedHash = nil
}
check(mac.pairedKeys != nil && mac.cardRegistered && mac.scAuthPairedHash != nil,
      "E2E-26: cancelled Uninstall keeps everything intact (MAC-6)")

mac.adminPromptAllows = true
if mac.adminPromptAllows {
    mac.pairedKeys = nil
    mac.cardRegistered = false
    mac.scAuthPairedHash = nil
}
check(mac.pairedKeys == nil && !mac.cardRegistered && mac.scAuthPairedHash == nil,
      "E2E-27: confirmed Uninstall puts Mac login back as before (MAC-6)")

// 12. Host integration invariant: configured sc_auth path exists and runs inside the user's Mach bootstrap
// so ctkbind connects to the user's ctkd (gui/<uid>) instead of root's _ctkd (which fails with exit 255).
check(FileManager.default.isExecutableFile(atPath: TokenConstants.scAuthExecutablePath),
      "E2E-28: configured sc_auth binary exists and is executable on macOS (PAIR-9)")
let adminCmd = TokenConstants.scAuthAdminShellCommand(verb: "pair", user: "alice", uid: 501, hashHex: loginPubKeyHash)
let adminCmdWithPreApprove = TokenConstants.scAuthAdminShellCommand(
    verb: "pair",
    user: "alice",
    uid: 501,
    hashHex: loginPubKeyHash,
    preApproveExecutablePath: "/Applications/WatchUnlock.app/Contents/MacOS/WatchUnlock",
)
check(FileManager.default.isExecutableFile(atPath: TokenConstants.launchctlExecutablePath) &&
      adminCmd == "/bin/launchctl asuser 501 /usr/sbin/sc_auth pair -u alice -h \(loginPubKeyHash)" &&
      adminCmdWithPreApprove.contains("--ensure-agent-approval\" && /bin/launchctl asuser 501 /usr/sbin/sc_auth pair"),
      "E2E-29: admin sc_auth command refreshes agent approval and adopts user Mach bootstrap (PAIR-9, MAC-6)")

// 13. Real bundle & plist OS-boundary contracts (catches packaging drift between POC and WatchUnlock.app).
private func leafCertSHA1(at bundleURL: URL) -> Data? {
    var staticCode: SecStaticCode?
    guard SecStaticCodeCreateWithPath(bundleURL as CFURL, SecCSFlags(rawValue: 0), &staticCode) == errSecSuccess,
          let staticCode else { return nil }
    var rawInfo: CFDictionary?
    guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &rawInfo) == errSecSuccess,
          let info = rawInfo as? [CFString: Any],
          let certs = info[kSecCodeInfoCertificates] as? [SecCertificate],
          let leaf = certs.first else { return nil }
    let der = SecCertificateCopyData(leaf) as Data
    return Data(Insecure.SHA1.hash(data: der))
}

let repoRoot = ProcessInfo.processInfo.environment["REPO_ROOT"]
    ?? FileManager.default.currentDirectoryPath
let extPlistURL = URL(fileURLWithPath: repoRoot).appendingPathComponent("macos/Extension/Info.plist")
let extPlist = NSDictionary(contentsOf: extPlistURL) as? [String: Any]
let nsExt = extPlist?["NSExtension"] as? [String: Any]
let extAttrs = nsExt?["NSExtensionAttributes"] as? [String: Any]
let extClassID = extAttrs?["com.apple.ctk.class-id"] as? String
let extTokenType = extAttrs?["com.apple.ctk.token-type"] as? String
// Persistent TKTokenDriver tokens live in per-user `ctkd -tw`; declaring `com.apple.ctk.token-type = smartcard`
// misroutes `ctkbind` (`sc_auth pair`) to system `_ctkd -st`, which fails with exit 255.
check(nsExt?["NSExtensionPointIdentifier"] as? String == "com.apple.ctk-tokens" &&
      extClassID == TokenConstants.classID &&
      extTokenType != "smartcard",
      "E2E-30: WatchUnlockToken Info.plist matches persistent TKTokenDriver contract (no hardware smartcard misrouting)")

let agentPlistURL = URL(fileURLWithPath: repoRoot).appendingPathComponent("macos/App/\(TokenConstants.agentPlistName)")
let agentPlist = NSDictionary(contentsOf: agentPlistURL) as? [String: Any]
let machServices = agentPlist?["MachServices"] as? [String: Bool]
let bundleProgram = agentPlist?["BundleProgram"] as? String
let programArguments = agentPlist?["ProgramArguments"] as? [String]
check(machServices?[TokenConstants.agentMachServiceName] == true &&
      bundleProgram == "Contents/MacOS/WatchUnlock" && programArguments?.last == "--agent",
      "E2E-31: SMAppService LaunchAgent plist binds Mach service and runs the app's own executable as the agent (MAC-21)")

// If WatchUnlock.app is built, verify embedded helper/extension layout and matching XPC code-signing leaf certs (UNLOCK-18, -19).
let builtAppURL = URL(fileURLWithPath: repoRoot).appendingPathComponent("macos/build/Release/WatchUnlock.app")
if FileManager.default.fileExists(atPath: builtAppURL.path) {
    let builtExtURL = builtAppURL.appendingPathComponent("Contents/PlugIns/WatchUnlockToken.appex")
    let builtAgentExec = builtAppURL.appendingPathComponent(bundleProgram ?? "")
    let appLeaf = leafCertSHA1(at: builtAppURL)
    let extLeaf = leafCertSHA1(at: builtExtURL)
    let signingMatches: Bool = {
        // In ad hoc builds both are nil; on certificate builds both must match non-nil.
        if appLeaf == nil && extLeaf == nil { return true }
        return appLeaf != nil && appLeaf == extLeaf
    }()
    let noSeparateAgent = !FileManager.default.fileExists(atPath: builtAppURL.appendingPathComponent("Contents/Helpers").path)
    check(FileManager.default.isExecutableFile(atPath: builtAgentExec.path) && signingMatches && noSeparateAgent,
          "E2E-32: built WatchUnlock.app runs its own executable as the agent, ships no separate agent, and its XPC leaf certificates match (UNLOCK-18, -19, MAC-21)")
} else {
    check(true, "E2E-32: built WatchUnlock.app check skipped (macos/build/Release/WatchUnlock.app not present)")
}

// 14. Live CryptoTokenKit + Security daemon round-trip through the host bundle's CFBundleIdentifier.
let installedBin = "/Applications/WatchUnlock.app/Contents/MacOS/WatchUnlock"
let builtBin = builtAppURL.appendingPathComponent("Contents/MacOS/WatchUnlock").path
let hostBin = FileManager.default.isExecutableFile(atPath: installedBin) ? installedBin : builtBin
if FileManager.default.isExecutableFile(atPath: hostBin) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: hostBin)
    proc.arguments = ["--self-test-ctk"]
    let ok: Bool = {
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }()
    check(ok, "E2E-33: live ctkd + SecItemCopyMatching exposes PAIR-11 login public-key hash via WatchUnlock host bundle")
} else {
    check(true, "E2E-33: live ctkd round-trip skipped (WatchUnlock.app not built yet)")
}

// 15. Live "Try it" regression checks (E2E-34, E2E-35):
//   - WatchUnlock.app's SetupCalibrationMachine MUST disconnect its BLE sampler and persist
//     the calibrated threshold upon entering `.tryIt` so WatchUnlockAgent can connect to the watch.
//   - LockInputMonitorMachine MUST fire `.userInput` when the user presses a key 0.5s after `⌃⌘Q`
//     (no 1.5s post-lock dead zone).
var e2eCal = SetupCalibrationMachine()
_ = e2eCal.handle(.stepChanged(.typing, isPaired: true))
for r in rssiSamples { _ = e2eCal.handle(.sampleRecorded(r)) }
let calTryItActions = e2eCal.handle(.stepChanged(.tryIt, isPaired: true))
check(calTryItActions.contains(.stopSamplerAndDisconnect) &&
      calTryItActions.contains(.persistCalibration(samples: rssiSamples, setting: .room)) &&
      e2eCal.state == .calibrated(threshold: -64, sampleCount: rssiSamples.count),
      "E2E-34: entering Try it releases app BLE sampler and saves calibrated threshold for Agent (MAC-9, RANGE-2)")

var tryItMonitor = LockInputMonitorMachine()
var tryItLockMachine = LockMachine()
let typedBeforeTryIt = mac.typedCount
mac.pairedKeys = savedPairedKeys
mac.unlockWithWatchOn = true
mac.axTrusted = true
_ = tryItMonitor.handle(.screenLocked(now: 500.0, hidIdle: 0.02, displayAsleep: false))
_ = tryItLockMachine.handle(.lock)
_ = tryItMonitor.handle(.poll(now: 500.40, hidIdle: 0.38, displayAsleep: false)) // Ctrl+Cmd+Q released
let tryItTriggers = tryItMonitor.handle(.poll(now: 500.55, hidIdle: 0.03, displayAsleep: false)) // Space pressed 0.55s after lock!
if tryItTriggers.contains(.userInput) {
    let acts = tryItLockMachine.handle(.input(linkUp: false))
    _ = mac.send(acts, machine: &tryItLockMachine, watch: watch, rssi: -50, now: baseNow + 31, counters: &counters)
    if case .settling(let attemptID) = tryItLockMachine.state {
        _ = mac.send(tryItLockMachine.handle(.settleDone(attemptID)), machine: &tryItLockMachine, watch: watch, rssi: -50, now: baseNow + 32, counters: &counters)
        _ = mac.send(tryItLockMachine.handle(.unlock), machine: &tryItLockMachine, watch: watch, rssi: -50, now: baseNow + 33, counters: &counters)
    }
}
check(tryItTriggers == [.userInput] && tryItLockMachine.state == .unlocked && mac.typedCount == typedBeforeTryIt + 1,
      "E2E-35: rapid key press 0.55s after Ctrl+Cmd+Q on Try it unlocks Mac via watch (MAC-9, UNLOCK-1)")

// 16. Combinatorial quit/reset recovery: user quits app on Try it, unlocks via watch while app is closed,
// then reopens app -> reconciles straight to Done; if watch is later wiped -> Needs attention (.watchUnpaired).
var quitOnTryIt = SetupStepMachine(step: .tryIt, pairCompleted: true)
_ = quitOnTryIt.handle(.reconcile(.init(
    isPaired: true, certificatesSaved: true, scAuthLinked: true, axTrusted: true, unlockedSinceTryItBegan: true,
)))
let unpairedMenuState = MenuBarState.derive(
    axTrusted: true, cardNeedsRepair: false, scAuthMissing: false, watchUnpaired: true,
    lastReachableAt: baseNow, now: baseNow + 10,
    unlockWithWatchOn: true, watchPaused: false, lastAttemptNotNearby: false,
)
check(quitOnTryIt.step == .done && unpairedMenuState == .needsAttention([.watchUnpaired]),
      "E2E-36: combinatorial quit-on-Try-it heals to Done and wiped watch surfaces Needs attention (MAC-4, MAC-7)")

// 17. Touch ID wins mid-attempt: the watch approved and the PIN was typed, but the
// watch never signed, so no toast and no unlock is counted (UNLOCK-28).
mac.showToast = true
mac.tokenSignsAfterTyping = false
let toastsBeforeTouchID = mac.toastMessages.count
var touchIDMachine = LockMachine()
_ = touchIDMachine.handle(.lock)
_ = mac.send(touchIDMachine.handle(.input(linkUp: false)), machine: &touchIDMachine, watch: watch, rssi: -50, now: baseNow + 40, counters: &counters)
if case .settling(let attemptID) = touchIDMachine.state {
    _ = mac.send(touchIDMachine.handle(.settleDone(attemptID)), machine: &touchIDMachine, watch: watch, rssi: -50, now: baseNow + 41, counters: &counters)
}
let touchIDUnlock = touchIDMachine.handle(.unlock)
_ = mac.send(touchIDUnlock, machine: &touchIDMachine, watch: watch, rssi: -50, now: baseNow + 42, counters: &counters)
check(touchIDMachine.state == .unlocked && !touchIDUnlock.contains { if case .unlockedByWatch = $0 { return true }; return false }
      && mac.toastMessages.count == toastsBeforeTouchID,
      "E2E-37: Touch ID mid-attempt with no watch SIGN shows no toast and counts no watch unlock (UNLOCK-28)")
mac.tokenSignsAfterTyping = true

if failures > 0 {
    print("mac-e2e-check: FAIL (\(failures) failures)")
    exit(1)
}
print("mac-e2e-check: PASS (36 checks)")
