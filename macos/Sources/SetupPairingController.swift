import Foundation
import CoreBluetooth
import CryptoKit
import os

private let log = Logger(subsystem: TokenConstants.macAppBundleID, category: "pairing")

/// Coordinates Mac-side BLE pairing (PAIR-1..6) and silent 1 Hz RSSI calibration
/// during setup (RANGE-1, RANGE-2), delegating all state transitions to
/// `MacPairingMachine` and `SetupCalibrationMachine`.
@Observable
@MainActor
final class SetupPairingController {
    var machine = MacPairingMachine()
    var calibrationMachine = SetupCalibrationMachine()

    private var pairingTask: Task<Void, Never>?
    private var rssiTask: Task<Void, Never>?
    private var authProbe: BluetoothAuthProbe?

    var rssiSampleCount: Int { calibrationMachine.sampleCount }

    var isScanningOrShowingCode: Bool {
        switch machine.state {
        case .lookingForWatch, .codeShown: return true
        default: return false
        }
    }

    func startPairing(
        macName: String,
        onCodeShown: (@MainActor @Sendable () -> Void)? = nil,
        onPaired: @escaping @MainActor @Sendable (String) -> Void,
    ) {
        pairingTask?.cancel()

        let currentAuth = CBCentralManager.authorization
        if currentAuth == .denied || currentAuth == .restricted {
            _ = machine.handle(.start(bluetoothAuthorized: false))
            return
        }

        if currentAuth == .notDetermined {
            let probe = BluetoothAuthProbe { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.authProbe = nil
                    if granted {
                        _ = self.machine.handle(.start(bluetoothAuthorized: true))
                        self.launchBlePairing(macName: macName, onCodeShown: onCodeShown, onPaired: onPaired)
                    } else {
                        _ = self.machine.handle(.start(bluetoothAuthorized: false))
                    }
                }
            }
            self.authProbe = probe
            probe.trigger()
            return
        }

        _ = machine.handle(.start(bluetoothAuthorized: true))
        launchBlePairing(macName: macName, onCodeShown: onCodeShown, onPaired: onPaired)
    }

    /// Stops any search and forgets the last result (PAIR-13), so the Pair step
    /// can start over after Remove Watch or Uninstall.
    func cancelPairing() {
        pairingTask?.cancel()
        pairingTask = nil
        _ = machine.handle(.reset)
    }

    func sendCalibration(_ event: SetupCalibrationMachine.Event) {
        calibrationMachine.rangeSetting = RssiPolicy.loadRangeSetting()
        let actions = calibrationMachine.handle(event)
        for action in actions {
            switch action {
            case .startSampler:
                launchRssiSamplerIfNeeded()
            case .stopSamplerAndDisconnect:
                rssiTask?.cancel()
                rssiTask = nil
            case .persistCalibration(let samples, _):
                let threshold = try? RssiPolicy.saveCalibration(samples: samples)
                log.info("setup calibration finished count=\(samples.count, privacy: .public) threshold=\(threshold ?? RssiPolicy.defaultThreshold, privacy: .public)")
            }
        }
    }

    /// Sends a calibration event and awaits BLE disconnect completion when stopping
    /// the sampler so `WatchUnlockAgent` has immediate exclusive access to the watch.
    func sendCalibrationAndAwaitDisconnect(_ event: SetupCalibrationMachine.Event) async {
        calibrationMachine.rangeSetting = RssiPolicy.loadRangeSetting()
        let actions = calibrationMachine.handle(event)
        for action in actions {
            switch action {
            case .startSampler:
                launchRssiSamplerIfNeeded()
            case .stopSamplerAndDisconnect:
                let task = rssiTask
                rssiTask?.cancel()
                rssiTask = nil
                await task?.value
                if task != nil {
                    try? await Task.sleep(for: .milliseconds(250))
                }
            case .persistCalibration(let samples, _):
                let threshold = try? RssiPolicy.saveCalibration(samples: samples)
                log.info("setup calibration finished count=\(samples.count, privacy: .public) threshold=\(threshold ?? RssiPolicy.defaultThreshold, privacy: .public)")
            }
        }
    }

    private func launchRssiSamplerIfNeeded() {
        guard rssiTask == nil else { return }
        rssiTask = Task.detached(priority: .utility) { [weak self] in
            let signer = WatchRemoteSigner()
            defer { signer.disconnect() }
            while !Task.isCancelled {
                if WatchSessionKey.isStored(), let rssi = signer.readRSSIOnce(timeout: 1.5) {
                    await MainActor.run { [weak self] in
                        self?.sendCalibration(.sampleRecorded(rssi))
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func launchBlePairing(
        macName: String,
        onCodeShown: (@MainActor @Sendable () -> Void)? = nil,
        onPaired: @escaping @MainActor @Sendable (String) -> Void,
    ) {
        pairingTask = Task.detached(priority: .userInitiated) { [weak self] in
            let ble = WatchBleCentral()
            defer { ble.disconnect() }

            func send(_ type: UInt8, _ payload: Data) -> Result<Data, Error> {
                let frame = WatchFraming.legacyEncode(type: type, payload: payload)
                switch ble.request(frame, timeout: 10) {
                case .failure(let e): return .failure(e)
                case .success(let raw):
                    guard let f = WatchFraming.decode(raw) else {
                        return .failure(WatchBleCentral.BLEError.badFrame)
                    }
                    if f.type == WatchFraming.typeError {
                        let reason = String(data: f.payload, encoding: .utf8) ?? "error"
                        return .failure(WatchBleCentral.BLEError.watchRejected(reason))
                    }
                    guard f.nonce == frame.subdata(in: 4 ..< 12) else {
                        return .failure(WatchBleCentral.BLEError.badFrame)
                    }
                    return .success(raw)
                }
            }

            // 1. Find a watch showing Pair a Mac and send PAIR_HELLO (PAIR-14: no
            // deadline; a watch that isn't showing Pair a Mac yet answers
            // pair:closed, and the search goes on until the person leaves the step).
            var helloReply: Data?
            var tryCount = 0
            while helloReply == nil && !Task.isCancelled {
                let outcome: PairingSearch.Outcome
                switch ble.scan(timeout: PairingSearch.scanSlice) {
                case .failure(let e):
                    if case WatchBleCentral.BLEError.timedOut = e { continue }
                    outcome = .connectFailed // Bluetooth off or busy: wait and look again
                case .success(let p):
                    if case .success = ble.connectAndPrepare(p, timeout: 20) {
                        switch send(WatchFraming.typePairHello, Data(macName.utf8.prefix(64))) {
                        case .success(let raw):
                            if let payload = WatchFraming.decode(raw)?.payload, payload.count >= 32 {
                                helloReply = payload
                                continue
                            }
                            outcome = .badReply
                        case .failure(WatchBleCentral.BLEError.watchRejected(let reason)):
                            outcome = .watchRejected(reason)
                        case .failure(WatchBleCentral.BLEError.badFrame):
                            outcome = .badReply
                        case .failure:
                            outcome = .connectFailed
                        }
                    } else {
                        outcome = .connectFailed
                    }
                }
                ble.disconnect()
                tryCount += 1
                guard PairingSearch.keepsLooking(after: outcome) else {
                    log.error("setup pairing stopped count=\(tryCount, privacy: .public)")
                    await MainActor.run { [weak self] in _ = self?.machine.handle(.failed) }
                    return
                }
                log.info("setup pairing still looking count=\(tryCount, privacy: .public)")
                try? await Task.sleep(for: .seconds(PairingSearch.retryDelay(after: outcome)))
            }
            if Task.isCancelled { return }
            guard let hello = helloReply else { return }
            let commit = hello.prefix(32)
            let rawWatchName = String(data: hello.suffix(from: 32), encoding: .utf8) ?? "Watch"
            let cleanWatchName = WatchName.strippingBluetoothSuffix(rawWatchName)

            // 2. PAIR_KEY
            let eph = P256.KeyAgreement.PrivateKey()
            let macPub = eph.publicKey.x963Representation
            let nonceM = WatchFraming.randomBytes(16)
            var keyPayload = macPub
            keyPayload.append(nonceM)

            guard case .success(let r2) = send(WatchFraming.typePairKey, keyPayload),
                  let reveal = WatchFraming.decode(r2)?.payload,
                  reveal.count == 81 else {
                await MainActor.run { [weak self] in _ = self?.machine.handle(.failed) }
                return
            }
            let watchPub = reveal.subdata(in: 0 ..< 65)
            let nonceW = reveal.subdata(in: 65 ..< 81)
            guard WatchPairingCrypto.commit(watchPub: watchPub, nonceW: nonceW) == commit,
                  let peer = try? P256.KeyAgreement.PublicKey(x963Representation: watchPub),
                  let z = try? eph.sharedSecretFromKeyAgreement(with: peer) else {
                await MainActor.run { [weak self] in _ = self?.machine.handle(.failed) }
                return
            }

            let zData = z.withUnsafeBytes { Data($0) }
            let t = WatchPairingCrypto.transcript(macPub: macPub, watchPub: watchPub, nonceM: nonceM, nonceW: nonceW)
            let code = WatchPairingCrypto.code(transcript: t)
            let kMac = WatchPairingCrypto.sessionKey(
                sharedSecret: zData, macPub: macPub, watchPub: watchPub, nonceM: nonceM, nonceW: nonceW,
            )
            let channelKeys = WatchPairingCrypto.channelKeys(
                sharedSecret: zData, macPub: macPub, watchPub: watchPub, nonceM: nonceM, nonceW: nonceW,
            )

            await MainActor.run { [weak self] in
                _ = self?.machine.handle(.codeReceived(code: code, watchName: cleanWatchName))
                onCodeShown?()
            }

            // 3. Poll PAIR_FINISH up to 120 s
            let deadline = Date().addingTimeInterval(120)
            while Date() < deadline && !Task.isCancelled {
                let finish = WatchFraming.legacyEncode(type: WatchFraming.typePairFinish, payload: Data())
                guard case .success(let raw) = ble.request(finish, timeout: 10),
                      let f = WatchFraming.decode(raw) else {
                    try? await Task.sleep(for: .seconds(1))
                    continue
                }
                if f.type == WatchFraming.typeError {
                    await MainActor.run { [weak self] in _ = self?.machine.handle(.failed) }
                    return
                }
                switch f.payload.first {
                case 1:
                    guard WatchFraming.verifyLegacy(f, key: kMac),
                          f.nonce == finish.subdata(in: 4 ..< 12) else {
                        await MainActor.run { [weak self] in _ = self?.machine.handle(.failed) }
                        return
                    }
                    let st = WatchSessionKey.store(channelKeys)
                    guard st == errSecSuccess else {
                        await MainActor.run { [weak self] in _ = self?.machine.handle(.failed) }
                        return
                    }
                    try? WatchName.store(cleanWatchName)
                    try? FileCounterStorage.shared.reset()
                    var snap = AgentStateStore.load()
                    snap.lastRefusalCode = nil
                    snap.lastAttemptOutcome = .ready
                    AgentStateStore.save(snap)
                    SystemBridge.notifyAgent("reloadKey")
                    await MainActor.run { [weak self] in
                        _ = self?.machine.handle(.confirmed(watchName: cleanWatchName))
                        onPaired(cleanWatchName)
                    }
                    return
                case 2:
                    await MainActor.run { [weak self] in _ = self?.machine.handle(.declined) }
                    return
                default:
                    try? await Task.sleep(for: .seconds(1))
                }
            }

            if !Task.isCancelled {
                await MainActor.run { [weak self] in _ = self?.machine.handle(.timedOut) }
            }
        }
    }
}

private final class BluetoothAuthProbe: NSObject, CBCentralManagerDelegate {
    private var central: CBCentralManager?
    private let onResult: (Bool) -> Void
    private var finished = false

    init(onResult: @escaping (Bool) -> Void) {
        self.onResult = onResult
        super.init()
    }

    func trigger() {
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard !finished else { return }
        switch CBCentralManager.authorization {
        case .allowedAlways:
            finished = true
            onResult(true)
        case .denied, .restricted:
            finished = true
            onResult(false)
        case .notDetermined:
            break
        @unknown default:
            break
        }
    }
}
