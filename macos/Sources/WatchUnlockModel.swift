import Foundation
import AppKit
import os

private let log = Logger(subsystem: TokenConstants.macAppBundleID, category: "model")

/// Main observable state for WatchUnlock.app (MAC-1..MAC-10, UNLOCK-7..11, RANGE-1..4).
@Observable
@MainActor
final class WatchUnlockModel {
    static let shared = WatchUnlockModel()

    private static let setupStepKey = "setupStep"
    private static let setupPairCompletedKey = "setupPairCompleted"
    private static let tryItBaselineUnlockCountKey = "tryItBaselineUnlockCount"
    private static let showInMenuBarKey = "showInMenuBar"

    var isPaired: Bool = false {
        didSet { noteModeChange() }
    }
    var watchDisplayName: String = ""
    var unlockWithWatchOn: Bool = false
    var showToastAfterUnlock: Bool = true
    var showInMenuBar: Bool = false {
        didSet { UserDefaults.standard.set(showInMenuBar, forKey: Self.showInMenuBarKey) }
    }
    var openAtLogin: Bool = false
    var rangeSetting: RangeSetting = .room
    var agentSnapshot: AgentStatusSnapshot = .initial
    var scAuthMissing: Bool = false
    var agentRequiresApproval: Bool = false

    var setupMachine: SetupStepMachine {
        didSet { noteModeChange() }
    }
    /// MAC-22: the app delegate shows or closes windows when the mode changes.
    var onModeChange: ((AppMode) -> Void)?
    @ObservationIgnored private var lastMode: AppMode?
    /// MAC-6: shown on Welcome after Reset, until setup moves on.
    var resetNotice: String?
    var loginLinkMachine = LoginLinkMachine()
    var maintenanceMachine = MaintenanceMachine()
    let pairingController = SetupPairingController()

    var loginLinkBusy: Bool { loginLinkMachine.isBusy }
    var loginLinkError: String? { loginLinkMachine.errorMessage }
    var loginLinkProgress: String? { loginLinkMachine.progressMessage }
    var loginLinkButtonTitle: String { loginLinkMachine.primaryButtonTitle }
    var repairMessage: String? { maintenanceMachine.message(for: .repair) }
    var removeWatchError: String? { maintenanceMachine.message(for: .removeWatch) }
    var resetMessage: String? { maintenanceMachine.message(for: .resetApp) }
    var maintenanceBusy: Bool { maintenanceMachine.isBusy }

    private var pollTask: Task<Void, Never>?
    private var lastScAuthCheck = Date.distantPast
    private var observers: [NSObjectProtocol] = []

    init() {
        let savedStepRaw = UserDefaults.standard.string(forKey: Self.setupStepKey)
        let savedStep = savedStepRaw.flatMap(SetupStepMachine.Step.init(rawValue:)) ?? .welcome
        let savedPairDone = UserDefaults.standard.bool(forKey: Self.setupPairCompletedKey)
        self.setupMachine = SetupStepMachine(step: savedStep, pairCompleted: savedPairDone)
        // MAC-22: the menu bar item is on by default once the app is ready.
        self.showInMenuBar = UserDefaults.standard.object(forKey: Self.showInMenuBarKey) as? Bool ?? true
        self.lastMode = AppMode(setupStep: savedStep, isPaired: false)

        refreshAll(checkScAuth: true)
        reconcileStartupAndSetupState()
        subscribeNotifications()
        startPolling()
    }

    var isWatchUnpairedOnWrist: Bool {
        let code = agentSnapshot.lastRefusalCode ?? ""
        return code == "watch-unpaired" || code == "unauth-reply"
    }

    var menuBarState: MenuBarState {
        guard isPaired else { return .ready }
        // The card is out between attempts (UNLOCK-26); only missing certificates
        // stop the agent adding it (MAC-7).
        let cardNeedsRepair = !SystemBridge.hasSavedCertificates()
        return MenuBarState.derive(
            axTrusted: agentSnapshot.axTrusted,
            cardNeedsRepair: cardNeedsRepair,
            scAuthMissing: scAuthMissing,
            watchUnpaired: isWatchUnpairedOnWrist,
            lastReachableAt: agentSnapshot.lastReachableAt,
            now: Date().timeIntervalSince1970,
            unlockWithWatchOn: unlockWithWatchOn,
            watchPaused: agentSnapshot.lastAttemptOutcome == .paused,
            lastAttemptNotNearby: agentSnapshot.lastAttemptOutcome == .notNearby,
        )
    }

    /// MAC-22: setting up or ready, from the setup machine.
    var appMode: AppMode {
        AppMode(setupStep: setupMachine.step, isPaired: isPaired)
    }

    /// MAC-22: every surface follows the mode (menu bar item, Settings, the
    /// window on open, quitting, open at login).
    var surfaces: AppMode.Surfaces {
        appMode.surfaces(menuBarPreferred: showInMenuBar,
                         needsAttention: isPaired && !menuBarState.needsAttentionReasons.isEmpty)
    }

    /// MAC-1, MAC-22: only while ready; then on unless hidden in Settings, and
    /// back whenever something in MAC-7 needs attention.
    var menuBarVisible: Bool { surfaces.menuBarItem }

    /// MAC-22: SwiftUI reports the item leaving the menu bar both when the person
    /// removes it (⌘-drag) and when the mode hides it. Only the first, while
    /// ready and while nothing forces it in, is the person's choice.
    func menuBarItemInsertionChanged(_ inserted: Bool) {
        let shown = AppMode.menuBarPreference(after: inserted, mode: appMode, current: showInMenuBar,
                                              needsAttention: isPaired && !menuBarState.needsAttentionReasons.isEmpty)
        if shown != showInMenuBar { showInMenuBar = shown }
    }

    private func noteModeChange() {
        let mode = appMode
        guard mode != lastMode else { return }
        lastMode = mode
        log.info("app:mode \(mode.description, privacy: .public)") // log-ok: a state, settingUp or ready
        // MAC-15, MAC-22: a login item only while ready.
        if SystemBridge.isOpenAtLoginEnabled() != surfaces.opensAtLogin {
            SystemBridge.setOpenAtLogin(surfaces.opensAtLogin)
        }
        if mode == .ready { resetNotice = nil }
        onModeChange?(mode)
    }

    var menuBarStatusLine: String {
        let watch = watchDisplayName.isEmpty ? "Watch" : watchDisplayName
        return "\(watch): \(menuBarState.label)"
    }

    var needsAccessibilityFix: Bool {
        isPaired && menuBarState.needsAttentionReasons.contains(.accessibilityOff)
    }

    /// MAC-7: the `sc_auth` pairing is missing; Repair puts it back.
    var needsLoginLinkRepair: Bool {
        isPaired && menuBarState.needsAttentionReasons.contains(.scAuthMissing)
    }

    /// MAC-7: the watch's certificates are gone; only a new pairing brings them back.
    var needsCertificates: Bool {
        isPaired && menuBarState.needsAttentionReasons.contains(.certificatesMissing)
    }

    var needsWatchRePair: Bool {
        isPaired && menuBarState.needsAttentionReasons.contains(.watchUnpaired)
    }

    var tryItRefusalHint: String? {
        guard let code = agentSnapshot.lastRefusalCode, !code.isEmpty else { return nil }
        if code == "watch-unpaired" || code == "unauth-reply" {
            return "This watch is no longer paired with your Mac. Click Remove Watch… to pair again."
        } else if code.contains("off-body") {
            return "Last try was skipped because your watch wasn't on your wrist."
        } else if code.contains("keyguard-locked") {
            return "Last try was skipped because your watch was locked. Unlock your watch and try again."
        } else if code.contains("paused") {
            return "WatchUnlock is paused on your watch. Turn off Pause on your watch and try again."
        } else if code.contains("bedtime") || code.contains("theater") || code.contains("battery") {
            return "Last try was skipped because your watch is in Bedtime, Theater, or Battery Saver mode."
        } else if code.contains("rssi") {
            return "Your watch looked too far away. Keep it near the keyboard and try again."
        } else if code == "transport" || code == "timeout" {
            return "Could not reach your watch over Bluetooth. Keep your watch unlocked near your Mac and try again."
        }
        return nil
    }

    var shouldShowSetupOnLaunch: Bool {
        surfaces.windowOnOpen == .setup
    }

    // MARK: - Actions

    /// MAC-2: writes agent-typing.txt synchronously before returning so the agent
    /// stops before the UI redraws. The card is out already, between attempts
    /// (UNLOCK-26), and an attempt in progress removes it on "switch off".
    func setUnlockWithWatch(_ on: Bool) {
        if let dir = try? KeyStore.storageDirectory() {
            let url = dir.appendingPathComponent("agent-typing.txt")
            try? (on ? "on\n" : "off\n").write(to: url, atomically: true, encoding: .utf8)
        }
        unlockWithWatchOn = on
        SystemBridge.notifyAgent("syncMode")
    }

    func setShowToast(_ on: Bool) {
        AgentStateStore.setShowToastEnabled(on)
        showToastAfterUnlock = on
    }

    func setOpenAtLogin(_ on: Bool) {
        SystemBridge.setOpenAtLogin(on)
        openAtLogin = SystemBridge.isOpenAtLoginEnabled()
    }

    func setRangeSetting(_ setting: RangeSetting) {
        try? RssiPolicy.saveRangeSetting(setting)
        rangeSetting = setting
    }

    func updateWatchName(_ newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try? WatchName.store(trimmed)
        watchDisplayName = trimmed
    }

    func advanceSetup(_ event: SetupStepMachine.Event) {
        let prev = setupMachine.step
        let next = setupMachine.handle(event)
        if prev == .welcome && next != .welcome { resetNotice = nil }
        if prev != .tryIt && next == .tryIt {
            recordTryItBaselineUnlockCount()
        }
        persistSetupProgress()
        isPaired = WatchSessionKey.isStored()
        pairingController.sendCalibration(.stepChanged(next, isPaired: isPaired))
        refreshAll(checkScAuth: true)
    }

    func persistSetupProgress() {
        UserDefaults.standard.set(setupMachine.step.rawValue, forKey: Self.setupStepKey)
        UserDefaults.standard.set(setupMachine.pairCompleted, forKey: Self.setupPairCompletedKey)
    }

    private func recordTryItBaselineUnlockCount() {
        let count = Int(clamping: AgentStateStore.load().unlockedCount)
        UserDefaults.standard.set(count, forKey: Self.tryItBaselineUnlockCountKey)
    }

    private func hasUnlockedSinceTryItBegan() -> Bool {
        guard UserDefaults.standard.object(forKey: Self.tryItBaselineUnlockCountKey) != nil else {
            return false
        }
        let baseline = UInt64(max(0, UserDefaults.standard.integer(forKey: Self.tryItBaselineUnlockCountKey)))
        return agentSnapshot.unlockedCount > baseline
    }

    /// Reconciles persisted setup state with actual Keychain / CTK / sc_auth / Accessibility
    /// state after a quit, crash, or external reset (MAC-4, PAIR-10).
    func reconcileStartupAndSetupState() {
        // MAC-16, UNLOCK-26: the card is out between attempts. One left in (by an
        // older build, a crash mid-setup, or an agent that died mid-attempt) makes
        // admin prompts and sudo refuse the password, so take it out. Never while
        // the screen is locked: an attempt may be using it.
        if !SystemBridge.isScreenLocked() {
            SystemBridge.removeCard()
        }
        let savedHash = SystemBridge.loginKeyHash()
        let scLinked = savedHash.map { SystemBridge.isScAuthPaired(hashHex: $0) } ?? false

        let prevStep = setupMachine.step
        let prevPairDone = setupMachine.pairCompleted
        let nextStep = setupMachine.handle(.reconcile(.init(
            isPaired: isPaired,
            certificatesSaved: SystemBridge.hasSavedCertificates(),
            scAuthLinked: scLinked,
            axTrusted: agentSnapshot.axTrusted || AXIsProcessTrusted(),
            unlockedSinceTryItBegan: hasUnlockedSinceTryItBegan(),
        )))

        if nextStep != prevStep || setupMachine.pairCompleted != prevPairDone {
            if prevStep != .tryIt && nextStep == .tryIt {
                recordTryItBaselineUnlockCount()
            }
            persistSetupProgress()
            refreshAll(checkScAuth: true)
        }
        if setupMachine.step == .tryIt {
            SystemBridge.registerAgentService()
            setUnlockWithWatch(true)
        }
        // MAC-15, MAC-22: while ready, the app opens at login, so the menu bar
        // item can show itself when something needs attention (MAC-7).
        if SystemBridge.isOpenAtLoginEnabled() != surfaces.opensAtLogin {
            SystemBridge.setOpenAtLogin(surfaces.opensAtLogin)
        }
        openAtLogin = SystemBridge.isOpenAtLoginEnabled()
    }

    /// Setup step 4: driven entirely by `LoginLinkMachine` (PAIR-9, PAIR-10, PAIR-11).
    func runLoginLinkStep() {
        let startActions = loginLinkMachine.handle(.start)
        guard !startActions.isEmpty else { return }

        Task { [weak self] in
            guard let self else { return }
            await self.executeLoginLinkActions(startActions)
        }
    }

    private func executeLoginLinkActions(_ actions: [LoginLinkMachine.Action]) async {
        for action in actions {
            switch action {
            case .pauseSetupSampler:
                await pairingController.sendCalibrationAndAwaitDisconnect(.loginLinkStarted)

            case .prepareCardViaAgent:
                do {
                    let hashHex = try await Task.detached(priority: .userInitiated) {
                        try SystemBridge.prepareCertificatesWithWatchApproval(onWatchReached: {
                            Task { @MainActor [weak self] in
                                guard let self else { return }
                                _ = self.loginLinkMachine.handle(.watchReached)
                            }
                        })
                    }.value
                    let next = loginLinkMachine.handle(.cardPrepared(hashHex: hashHex))
                    await executeLoginLinkActions(next)
                } catch let linkError as WatchRemoteSigner.LinkError {
                    let failure: LoginLinkMachine.Failure
                    switch linkError {
                    case .rejected(let reason):
                        failure = .fromWatchReason(reason)
                    case .transport:
                        failure = .watchUnreachable
                    default:
                        failure = .watchRefused("link")
                    }
                    let next = loginLinkMachine.handle(.cardPrepFailed(failure))
                    await executeLoginLinkActions(next)
                } catch {
                    let code = (error as NSError).code
                    let failure: LoginLinkMachine.Failure = (code == -10) ? .agentUnavailable : .watchUnreachable
                    let next = loginLinkMachine.handle(.cardPrepFailed(failure))
                    await executeLoginLinkActions(next)
                }

            case .promptAdminScAuthPair(let hashHex):
                let adminRes = SystemBridge.runScAuthPair(hashHex: hashHex)
                let next: [LoginLinkMachine.Action]
                switch adminRes {
                case .success:
                    SystemBridge.registerAgentService()
                    SystemBridge.notifyAgent("reloadKey")
                    next = loginLinkMachine.handle(.adminSucceeded)
                case .cancelled:
                    next = loginLinkMachine.handle(.adminCancelled)
                case .failed(let msg):
                    next = loginLinkMachine.handle(.adminFailed(msg))
                }
                await executeLoginLinkActions(next)
                NSApp.activate(ignoringOtherApps: true)

            case .removeCard:
                SystemBridge.removeCard()

            case .dropAgentSetupLink:
                SystemBridge.notifyAgent("dropSetupLink")
                if case .failed = loginLinkMachine.state {
                    pairingController.sendCalibration(.loginLinkFailed)
                }

            case .rollbackCardRegistration:
                SystemBridge.removeCard()
                SystemBridge.clearLoginKeyHash()

            case .advanceSetupStep:
                advanceSetup(.loginLinkSucceeded)
            }
        }
    }

    func openAccessibilityAndPrompt() {
        // The agent asks macOS to list it in Accessibility. It must be listening
        // first: a notification sent while it starts is lost (2026-12-02).
        Task.detached(priority: .userInitiated) {
            SystemBridge.registerAgentService()
            _ = SystemBridge.waitForAgentAlive(timeout: 5)
            SystemBridge.notifyAgent("promptAx")
            await MainActor.run { SystemBridge.openAccessibilitySettings() }
        }
    }

    func enableTypingForTryIt() {
        Task { [weak self] in
            guard let self else { return }
            var snap = AgentStateStore.load()
            if snap.lastRefusalCode != nil {
                snap.lastRefusalCode = nil
                AgentStateStore.save(snap)
                self.agentSnapshot = snap
            }
            // Finalize setup RSSI calibration and release any app-side BLE connection
            // BEFORE enabling WatchUnlockAgent typing on the Try It step!
            await self.pairingController.sendCalibrationAndAwaitDisconnect(.stepChanged(.tryIt, isPaired: true))
            SystemBridge.registerAgentService()
            self.setUnlockWithWatch(true)
        }
    }

    // MARK: - Troubleshooting (MaintenanceMachine: MAC-6, MAC-7, MAC-16, MAC-17)

    private func maintenanceReality() -> MaintenanceMachine.Reality {
        let hash = SystemBridge.loginKeyHash()
        return MaintenanceMachine.Reality(
            loginKeyHash: hash,
            scAuthPaired: hash.map { SystemBridge.isScAuthPaired(hashHex: $0) } ?? false,
            certificatesSaved: SystemBridge.hasSavedCertificates(),
        )
    }

    /// Remove Watch: the `sc_auth` unpair (one admin prompt, card out first) runs
    /// before anything local is deleted. Returns `true` once the watch is removed;
    /// on a cancelled or failed prompt nothing local changes (MAC-17).
    @discardableResult
    func removeWatch(startAtPairStep: Bool = true) -> Bool {
        pendingRemoveWatchStartsAtPair = startAtPairStep
        let actions = maintenanceMachine.handle(.start(.removeWatch, maintenanceReality()))
        executeMaintenanceActions(actions)
        refreshAll(checkScAuth: true)
        return maintenanceMachine.state == .finished(.watchRemoved)
    }

    /// Repair: puts back a missing `sc_auth` pairing (one admin prompt, card out
    /// first) and leaves the card out (MAC-7, UNLOCK-26).
    func repair() {
        let actions = maintenanceMachine.handle(.start(.repair, maintenanceReality()))
        executeMaintenanceActions(actions)
        refreshAll(checkScAuth: true)
    }

    /// MAC-6: Reset. The `sc_auth` unpair (one admin prompt, card out first) runs
    /// first; only after it succeeds go the card, the agent, the login item, the
    /// session key, the storage folder and the settings, and setup starts over
    /// at Welcome (MAC-22). A cancelled prompt removes nothing.
    func resetApp() {
        let actions = maintenanceMachine.handle(.start(.resetApp, maintenanceReality()))
        executeMaintenanceActions(actions)
    }

    private var pendingRemoveWatchStartsAtPair = false

    private func executeMaintenanceActions(_ actions: [MaintenanceMachine.Action]) {
        for action in actions {
            switch action {
            case .removeCard:
                SystemBridge.removeCard()

            case .registerAgent:
                SystemBridge.registerAgentService()

            case .runScAuthPair(let hashHex):
                let res = SystemBridge.runScAuthPair(hashHex: hashHex)
                SystemBridge.notifyAgent("dropSetupLink")
                executeMaintenanceActions(maintenanceMachine.handle(Self.adminEvent(res)))

            case .runScAuthUnpair(let hashHex):
                let res = SystemBridge.runScAuthUnpair(hashHex: hashHex)
                executeMaintenanceActions(maintenanceMachine.handle(Self.adminEvent(res)))
                NSApp.activate(ignoringOtherApps: true)

            case .deleteWatchState:
                deleteWatchState()
                UserDefaults.standard.removeObject(forKey: Self.tryItBaselineUnlockCountKey)
                setupMachine = SetupStepMachine(step: pendingRemoveWatchStartsAtPair ? .pair : .welcome, pairCompleted: false)
                persistSetupProgress()

            case .deleteAllLocalState:
                deleteWatchState()
                SystemBridge.unregisterAgentService()
                SystemBridge.setOpenAtLogin(false)
                if let dir = try? KeyStore.storageDirectory() {
                    try? FileManager.default.removeItem(at: dir)
                }
                UserDefaults.standard.removeObject(forKey: Self.setupStepKey)
                UserDefaults.standard.removeObject(forKey: Self.setupPairCompletedKey)
                UserDefaults.standard.removeObject(forKey: Self.tryItBaselineUnlockCountKey)
                UserDefaults.standard.removeObject(forKey: Self.showInMenuBarKey)
                showInMenuBar = true
                resetNotice = maintenanceMachine.message(for: .resetApp)
                var fresh = setupMachine
                _ = fresh.handle(.appReset)
                setupMachine = fresh
                persistSetupProgress()
                refreshAll(checkScAuth: false)
            }
        }
    }

    private static func adminEvent(_ result: AdminCommandResult) -> MaintenanceMachine.Event {
        switch result {
        case .success: return .adminSucceeded
        case .cancelled: return .adminCancelled
        case .failed(let msg): return .adminFailed(msg)
        }
    }

    /// Everything that ties this Mac to the watch: typing off, the session key,
    /// the name, the counters, the card, the certificates and the login key hash.
    private func deleteWatchState() {
        pairingController.cancelPairing()
        pairingController.sendCalibration(.reset)
        _ = loginLinkMachine.handle(.reset)
        setUnlockWithWatch(false)
        WatchSessionKey.delete()
        WatchName.forget()
        try? FileCounterStorage.shared.reset()
        SystemBridge.removeCard()
        SystemBridge.deleteSavedCertificates()
        SystemBridge.clearLoginKeyHash()
        var snap = AgentStateStore.load()
        snap.lastRefusalCode = nil
        snap.lastAttemptOutcome = .ready
        AgentStateStore.save(snap)
        SystemBridge.notifyAgent("reloadKey")
    }

    // MARK: - Refresh & notifications

    func refreshAll(checkScAuth: Bool = false) {
        isPaired = WatchSessionKey.isStored()
        watchDisplayName = WatchName.load() ?? ""
        showToastAfterUnlock = AgentStateStore.isShowToastEnabled()
        openAtLogin = SystemBridge.isOpenAtLoginEnabled()
        agentRequiresApproval = SystemBridge.isAgentRequiresApproval()
        rangeSetting = RssiPolicy.loadRangeSetting()
        agentSnapshot = AgentStateStore.load()

        if let dir = try? KeyStore.storageDirectory(),
           let mode = try? String(contentsOf: dir.appendingPathComponent("agent-typing.txt"), encoding: .utf8) {
            unlockWithWatchOn = mode.trimmingCharacters(in: .whitespacesAndNewlines) == "on"
        } else {
            unlockWithWatchOn = false
        }

        if checkScAuth || Date().timeIntervalSince(lastScAuthCheck) > 60 {
            lastScAuthCheck = Date()
            if isPaired, let hash = SystemBridge.savedLoginKeyHash() {
                scAuthMissing = !SystemBridge.isScAuthPaired(hashHex: hash)
            } else {
                scAuthMissing = false
            }
        }

        if setupMachine.step == .typing && agentSnapshot.axTrusted {
            advanceSetup(.accessibilityGranted)
            NSApp.activate(ignoringOtherApps: true)
        } else if setupMachine.step == .tryIt && hasUnlockedSinceTryItBegan() {
            advanceSetup(.unlockedByWatch)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func subscribeNotifications() {
        let dnc = DistributedNotificationCenter.default()
        let o1 = dnc.addObserver(forName: TokenConstants.unlockedByWatchNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let name = self.watchDisplayName.isEmpty ? "Watch" : self.watchDisplayName
                UnlockToastController.shared.show(watchName: name)
                if self.setupMachine.step == .tryIt {
                    self.advanceSetup(.unlockedByWatch)
                    NSApp.activate(ignoringOtherApps: true)
                }
                self.refreshAll()
            }
        }
        let o2 = dnc.addObserver(forName: TokenConstants.agentStateChangedNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAll()
            }
        }
        observers = [o1, o2]
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { break }
                self?.refreshAll()
            }
        }
    }
}
