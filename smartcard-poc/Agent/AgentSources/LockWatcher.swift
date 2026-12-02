import Foundation
import AppKit
import ApplicationServices
import CryptoKit
import IOKit
import os

/// The I/O adapter around `LockMachine`.
///
/// All the decisions live in the machine on the main queue. This class only
/// translates observations (distributed lock/unlock notifications, HID idle
/// input, display-sleep polling, the typing-mode file) into machine events and
/// carries out the actions: BLE connect/approve/disconnect, timers, CGEvent
/// typing and the unlock toast hook.
///
/// Typing mode, read fresh on every trigger from
/// `<app group>/agent-typing.txt`:
///   "on"       approve → type
///   "dry-run"  approve → log "would type" (no keystrokes)
///   anything else / missing → off (no connection, no approval request)
/// `WatchUnlockAgent --no-typing` hard-disables typing regardless of the file.
/// The mode is checked once more immediately before typing.
///
/// Battery policy is the machine's: connect on display wake / input while
/// locked, drop after 30 s without input and 3 s after unlock. No keepalive,
/// no connection on lock or on (dark) system wake.
///
/// The card is transient, also by the machine (UNLOCK-26): this class adds it
/// right before typing for an approved attempt and removes it whenever the
/// machine says so, by running `WatchUnlock --card-on/--card-off`.
///
/// `@unchecked Sendable`: confinement is by queue, not by actor. The machines
/// and the attempt state are touched only on the main queue; `work` touches
/// only the BLE client and the card commands, and hands results back with
/// `DispatchQueue.main.async`. Swift 6 (the app target, MAC-21) can't prove
/// that for GCD hops on its own.
final class LockWatcher: @unchecked Sendable {
    private let log = Logger(subsystem: "io.github.marcoslor.watchunlock.agent", category: "lock")
    private let link: WatchRemoteSigner
    private let hardDisabled: Bool
    private let macName: String
    private let work = DispatchQueue(label: "io.github.marcoslor.watchunlock.lockwatcher") // gcd: BLE calls block; keep them off the main queue

    /// The two pure state machines. Touched only on the main queue.
    private var machine = LockMachine()
    private var inputMonitor = LockInputMonitorMachine()

    private var syncedMode: TypingMode?
    private var attemptStartedAt = Date.distantPast
    private var approvalResult: (id: UInt64, code: String?, ms: Int)?
    private var typedAt: Date?
    private var refusalCodes: [UInt64: String] = [:]
    private var attemptRssi: [UInt64: Int] = [:]
    private var attemptEndLogged = Set<UInt64>()
    private var lastAxTrusted: Bool?
    private var lastSetupApproveAt = Date.distantPast
    private let activeAttemptLock = NSLock()
    private var activeApprovingID: UInt64?
    /// Before the card went in (UNLOCK-27): the placeholder of loginwindow's
    /// secure field found in its window tree, and of the focused element (the
    /// fallback), plus loginwindow's pid. Compared only, never logged.
    private var cardBaseline: CardBaseline?
    private struct CardBaseline {
        let id: UInt64
        let pid: pid_t?
        let tree: String?
        let focus: String?
    }

    private var approvalTimer: DispatchWorkItem? // gcd: per-attempt timer; cancelled when the attempt ends
    private var settleTimer: DispatchWorkItem?   // gcd: per-attempt timer; cancelled when the attempt ends
    private var typedTimer: DispatchWorkItem?    // gcd: per-attempt timer; cancelled when the attempt ends
    private var cooldownTimer: DispatchWorkItem? // gcd: per-attempt timer; cancelled when the attempt ends
    private var unlockDrop: DispatchWorkItem?    // gcd: delayed disconnect; cancelled by cancelPendingDrop

    /// The future Mac app shows the "unlocked by watch" toast here.
    var onUnlockedByWatch: (() -> Void)?

    enum TypingMode: String { case off, on, dryRun = "dry-run" }

    /// Runs `WatchUnlock --card-on/--card-off` (only the host app can change its
    /// token's configuration). Blocking; call on `work`, so a removal queued
    /// after an insertion always runs after it.
    @discardableResult
    private func runCard(_ on: Bool, reason: String) -> Int32 {
        let recorded = (try? KeyStore.storageDirectory())
            .flatMap { try? String(contentsOf: $0.appendingPathComponent("app-path.txt"), encoding: .utf8) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let app = AgentLaunchPolicy.hostAppExecutable(
            ownBundleIdentifier: Bundle.main.bundleIdentifier, ownExecutable: Bundle.main.executablePath,
            recorded: recorded, isExecutable: { FileManager.default.isExecutableFile(atPath: $0) },
        ) else {
            log.error("card:\(on ? "on" : "off", privacy: .public) failed reason=no-app-path")
            return -1
        }
        let t0 = Date()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: app)
        p.arguments = [on ? "--card-on" : "--card-off"]
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do { try p.run(); p.waitUntilExit() } catch { return -1 }
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        log.info("card:\(on ? "on" : "off", privacy: .public) status=\(p.terminationStatus, privacy: .public) ms=\(ms, privacy: .public) why=\(reason, privacy: .public)")
        return p.terminationStatus
    }

    init(link: WatchRemoteSigner, hardDisabled: Bool, macName: String) {
        self.link = link
        self.hardDisabled = hardDisabled
        self.macName = macName
    }

    static func typingFileURL() -> URL? {
        (try? KeyStore.storageDirectory())?.appendingPathComponent("agent-typing.txt")
    }

    func typingMode() -> TypingMode {
        if hardDisabled { return .off }
        guard let url = Self.typingFileURL(),
              let s = try? String(contentsOf: url, encoding: .utf8) else { return .off }
        return TypingMode(rawValue: s.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .off
    }

    func start() {
        // UNLOCK-26: whatever happened before this start, the card goes away.
        send(.agentStarted)
        // MAC-14: read the session keys at start, while the person is at the desktop.
        work.async { [link = self.link, log = self.log] in
            let ok = link.preloadKey()
            log.info("session-key:\(ok ? "loaded" : "unreadable", privacy: .public)")
        }
        let mode = typingMode()
        let axTrustedState = AXIsProcessTrusted()
        let hardDisabledState = hardDisabled
        lastAxTrusted = axTrustedState
        updateAxTrustedState(axTrustedState)
        log.info("LockWatcher start mode=\(mode.rawValue, privacy: .public) hardDisabled=\(hardDisabledState, privacy: .public) axTrusted=\(axTrustedState, privacy: .public)")
        print("LockWatcher: typing=\(mode.rawValue) hardDisabled=\(hardDisabled) accessibilityTrusted=\(axTrustedState)") // log-ok: mode and boolean trust state, no personal data
        syncMode()

        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.didLock()
        }
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.didUnlock()
        }
        dnc.addObserver(forName: TokenConstants.agentCommandNotification, object: nil, queue: .main) { [weak self] note in
            let cmd = note.object as? String
            if cmd == "reloadKey" {
                self?.work.async { self?.link.reloadKey() }
            } else if cmd == "syncMode" {
                self?.syncMode()
            } else if cmd == "promptAx" {
                let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(opts)
                self?.pollAccessibility()
            } else if cmd == "pingAgent" {
                if let dir = try? KeyStore.storageDirectory() {
                    try? "\(Date().timeIntervalSince1970)\n".write(
                        to: dir.appendingPathComponent("agent-pong.txt"),
                        atomically: true,
                        encoding: .utf8,
                    )
                }
            } else if cmd == "prepareCardCerts" {
                self?.work.async { self?.prepareCardCertsOnWorkQueue() }
            } else if cmd == "ensureApprovalFresh" {
                self?.work.async { self?.ensureApprovalFreshOnWorkQueue() }
            } else if cmd == "dropSetupLink" {
                self?.work.async { self?.link.disconnect() }
            }
        }
        // The Agent may (re)start while the screen is already locked.
        if let d = CGSessionCopyCurrentDictionary() as? [String: Any],
           (d["CGSSessionScreenIsLocked"] as? Bool) == true {
            didLock()
        }
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.pollAccessibility() }
    }

    private func pollAccessibility() {
        let isAxTrusted = AXIsProcessTrusted()
        guard isAxTrusted != lastAxTrusted else { return }
        lastAxTrusted = isAxTrusted
        log.info("accessibility changed axTrusted=\(isAxTrusted, privacy: .public)")
        updateAxTrustedState(isAxTrusted)
        DistributedNotificationCenter.default().postNotificationName(TokenConstants.agentStateChangedNotification, object: nil, userInfo: nil, deliverImmediately: true)
    }

    private func updateAxTrustedState(_ trusted: Bool) {
        var snap = AgentStateStore.load()
        snap.axTrusted = trusted
        AgentStateStore.save(snap)
    }

    // MARK: - Observations → events

    private func didLock() {
        let now = Date().timeIntervalSince1970
        let asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        _ = inputMonitor.handle(.screenLocked(now: now, hidIdle: Self.hidIdleSeconds(), displayAsleep: asleep))
        send(.lock)
        log.info("screen locked (watch link stays down until someone is at the lock screen)")
        work.async { RegistrationRepair.check(reason: "lock") }
    }

    private func didUnlock() {
        _ = inputMonitor.handle(.screenUnlocked)
        log.info("screen unlocked")
        send(.unlock)
    }

    /// The token's SIGN went through the watch (AgentXPC, any queue). Only an
    /// attempt in Typed counts it; the machine ignores it anywhere else (UNLOCK-28).
    func watchSigned() {
        DispatchQueue.main.async { [weak self] in self?.send(.watchSigned) } // gcd: machine events on the main queue
    }

    /// Keep the machine's enabled flag in step with the typing-mode file.
    /// Called on each input and display wake, as the mode used to be read there.
    private func syncMode() {
        let mode = typingMode()
        guard mode != syncedMode else { return }
        syncedMode = mode
        send(mode == .off ? .switchOff : .switchOn)
    }

    private func tick() {
        guard inputMonitor.isLocked else { return }
        let now = Date()
        let asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        let idle = Self.hidIdleSeconds()
        let triggers = inputMonitor.handle(.poll(now: now.timeIntervalSince1970, hidIdle: idle, displayAsleep: asleep))

        for trigger in triggers {
            switch trigger {
            case .displayWoke:
                log.info("display woke while locked")
                syncMode()
                send(.displayWake)
            case .idleTimeout30s:
                send(.idle30s)
            case .userInput:
                switch machine.state {
                case .locked, .linked:
                    attemptStartedAt = now
                    approvalResult = nil
                    typedAt = nil
                default:
                    break
                }
                userActivityWhileLocked(idleNow: idle)
            }
        }
    }

    private func userActivityWhileLocked(idleNow: Double) {
        syncMode()
        let mode = typingMode()
        log.info("activity while locked (idle=\(String(format: "%.2f", idleNow), privacy: .public)s) typing=\(mode.rawValue, privacy: .public)") // log-ok: HID idle duration and typing mode, no personal data
        send(.input(linkUp: link.isConnected))
    }

    // MARK: - One machine, main queue only

    private func send(_ event: LockMachine.Event) {
        let before = machine.state
        let actions = machine.handle(event)
        activeAttemptLock.lock()
        if case .approving(let id) = machine.state {
            activeApprovingID = id
        } else {
            activeApprovingID = nil
        }
        activeAttemptLock.unlock()
        logAttemptEnd(before: before, event: event)
        execute(actions)
    }

    private func isAttemptStillApproving(_ id: UInt64) -> Bool {
        activeAttemptLock.lock()
        defer { activeAttemptLock.unlock() }
        return activeApprovingID == id
    }

    private func execute(_ actions: [LockMachine.Action]) {
        guard !actions.isEmpty else { return }
        // Any non-empty action list means the attempt changed: its timers are
        // stale now. The one stale-event case (UNLOCK-21) returns no actions.
        cancelAttemptTimers()
        let alsoAsksApproval = actions.contains {
            if case .askApproval = $0 { return true }
            return false
        }
        for action in actions {
            switch action {
            case .connect:
                // When `.askApproval` is in the same batch, `approveWithRssi` connects
                // directly so a single failed scan never runs twice back-to-back on `work`.
                if !alsoAsksApproval {
                    connect()
                }
            case .askApproval(let id):
                askApproval(id)
            case .startApprovalTimer(let id, let seconds):
                refusalCodes[id] = "timeout"
                schedule(.refused(id), after: TimeInterval(seconds), in: &approvalTimer)
            case .waitForSettle(let id):
                let wait = max(0, 0.9 - Date().timeIntervalSince(attemptStartedAt))
                schedule(.settleDone(id), after: wait, in: &settleTimer)
            case .insertCard(let id):
                insertCard(id)
            case .removeCard(let why):
                cardBaseline = nil
                work.async { [weak self] in self?.runCard(false, reason: why.rawValue) }
            case .type(let id):
                performType(id)
            case .startTypedTimer(let id, let seconds):
                refusalCodes[id] = "timeout"
                schedule(.typedTimeout(id), after: TimeInterval(seconds), in: &typedTimer)
            case .unlockedByWatch(let id):
                log.info("unlocked by watch for attempt \(id, privacy: .public); toast handed to the app")
                var snap = AgentStateStore.load()
                snap.lastAttemptOutcome = .ready
                snap.lastRefusalCode = nil
                snap.unlockedCount &+= 1
                snap.lastUnlockedAt = Date().timeIntervalSince1970
                AgentStateStore.save(snap)
                DistributedNotificationCenter.default().postNotificationName(TokenConstants.unlockedByWatchNotification, object: nil, userInfo: nil, deliverImmediately: true)
                DistributedNotificationCenter.default().postNotificationName(TokenConstants.agentStateChangedNotification, object: nil, userInfo: nil, deliverImmediately: true)
                if let cb = onUnlockedByWatch {
                    cb()
                } else if let lockURL = try? WindowProcessPresence.lockURL(),
                          !WindowProcessPresence.isRunning(lockURL: lockURL),
                          Bundle.main.bundleIdentifier == TokenConstants.macAppBundleID,
                          let exe = Bundle.main.executablePath {
                    // The window process shows the toast itself when it runs
                    // (unlockedByWatch). Otherwise a short-lived `WatchUnlock --toast`
                    // does: the agent never opens a window, or AppKit would make it
                    // an app in the background whose scans find no watch (UNLOCK-9,
                    // MAC-23, R-AGENT-1).
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: exe)
                    p.arguments = ["--toast"]
                    do { try p.run() } catch {
                        log.error("toast helper failed to start")
                    }
                }
            case .drop:
                unlockDrop?.cancel()
                unlockDrop = nil
                work.async { [link, log] in
                    link.disconnect()
                    log.info("watch link closed")
                }
            case .dropAfter3s:
                let item = DispatchWorkItem { [weak self] in // gcd: delayed disconnect, cancelled on lock
                    guard let self, !self.inputMonitor.isLocked else { return }
                    self.work.async { [link = self.link, log = self.log] in
                        link.disconnect()
                        log.info("unlocked -> watch link closed")
                    }
                }
                unlockDrop?.cancel()
                unlockDrop = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item) // gcd: delayed disconnect on the main queue
            case .cancelPendingDrop:
                unlockDrop?.cancel()
                unlockDrop = nil
            case .startCooldown:
                let item = DispatchWorkItem { [weak self] in // gcd: cooldown timer for the current attempt
                    guard let self else { return }
                    self.send(.cooldownDone(linkUp: self.link.isConnected))
                }
                cooldownTimer?.cancel()
                cooldownTimer = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: item) // gcd: 2 s cooldown, UNLOCK-3
            }
        }
    }

    private func connect() {
        work.async { [link, log] in
            let t0 = Date()
            if let ms = link.connectNow(scanTimeout: 3.5, connectTimeout: 3.5) {
                log.info("connect: link up in \(ms, privacy: .public) ms (total \(Int(Date().timeIntervalSince(t0) * 1000), privacy: .public) ms)")
            } else {
                log.warning("connect: watch unreachable")
            }
        }
    }

    private func askApproval(_ id: UInt64) {
        let t0 = Date()
        work.async { [weak self] in // gcd: the BLE approve request blocks; never on the main queue
            guard let self, self.isAttemptStillApproving(id) else { return }
            var code: String?
            var rssi = -127
            do {
                let res = try self.link.approveWithRssi(macName: self.macName, scanTimeout: 3.2)
                rssi = res.rssi
            } catch {
                code = Self.refusalCode(error)
                rssi = self.link.lastAttemptRssi ?? -127
            }
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            DispatchQueue.main.async { [weak self] in // gcd: results must reach the machine on the main queue
                guard let self else { return }
                self.approvalResult = (id: id, code: code, ms: ms)
                self.refusalCodes[id] = code ?? "approved"
                self.attemptRssi[id] = rssi
                self.send(code == nil ? .approved(id) : .refused(id))
            }
        }
    }

    /// UNLOCK-26: add the card for an approved attempt, right before typing.
    /// Not while unlocked and not unless typing is on (a dry run never adds it);
    /// `performType` then reports `typeSkipped` and the machine removes it.
    private func insertCard(_ id: UInt64) {
        guard inputMonitor.isLocked, typingMode() == .on else {
            log.info("card: not inserted for attempt \(id, privacy: .public) (unlocked or typing not on)")
            return
        }
        let pid = TypingTarget.verifiedLoginwindowPID()
        cardBaseline = CardBaseline(id: id, pid: pid,
                                    tree: pid.flatMap { TypingTarget.treeField(pid: $0) }?.placeholder,
                                    focus: TypingTarget.observe(sessionLocked: true).placeholder)
        work.async { [weak self] in self?.runCard(true, reason: "approved") }
    }

    /// Presses the keys, or tells the machine it didn't (`typeSkipped`), so a
    /// skipped attempt never shows the toast (UNLOCK-8). Events go out after
    /// the current action list, never re-entrantly.
    private func performType(_ id: UInt64) {
        guard inputMonitor.isLocked else {
            log.info("unlocked meanwhile; not typing for attempt \(id, privacy: .public)")
            DispatchQueue.main.async { [weak self] in self?.send(.typeSkipped(id)) } // gcd: after this action list
            return
        }
        // The file may have been turned off while we waited for the settle.
        switch typingMode() {
        case .on:
            guard let baseline = cardBaseline, baseline.id == id else {
                log.warning("typing:refused reason=card-not-inserted attempt=\(id, privacy: .public)")
                DispatchQueue.main.async { [weak self] in self?.send(.typeSkipped(id)) } // gcd: after this action list
                return
            }
            // UNLOCK-27: `work` runs this after the card insertion queued just
            // before. Wait for loginwindow to swap the field, then type. The
            // field is found in loginwindow's window tree, since focus may sit
            // on a button (2026-12-02), with the focused element as fallback.
            // AX calls are slow at the lock screen (30 polls took 4.1 s), so
            // the 3 s budget is wall clock.
            work.async { [weak self] in // gcd: polls Accessibility for up to 3 s; never on the main queue
                guard let self else { return }
                let t0 = Date()
                let deadline = t0.addingTimeInterval(3)
                var pid = baseline.pid
                var switched = false
                while Date() < deadline {
                    usleep(100_000)
                    if pid == nil { pid = TypingTarget.verifiedLoginwindowPID() }
                    let treeNow = pid.flatMap { TypingTarget.treeField(pid: $0) }
                    let focusNow = TypingTarget.observe(sessionLocked: true)
                    if TypingTarget.switchDetected(treeBefore: baseline.tree, treeNow: treeNow,
                                                   focusBefore: baseline.focus, focusNow: focusNow) {
                        switched = true
                        break
                    }
                }
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                DispatchQueue.main.async { [weak self] in // gcd: type on the main queue
                    self?.typeIntoCardField(id, switched: switched, waitedMs: ms)
                }
            }
        case .dryRun:
            let targetState: String
            switch TypingTarget.verdict(TypingTarget.observe(sessionLocked: inputMonitor.isLocked)) {
            case .ok: targetState = "ok"
            case .refused(let reason): targetState = reason
            }
            log.info("dry-run: would type throwaway PIN for attempt \(id, privacy: .public) target=\(targetState, privacy: .public)")
            DispatchQueue.main.async { [weak self] in self?.send(.typeSkipped(id)) } // gcd: after this action list
        case .off:
            log.warning("typing turned off before typing attempt \(id, privacy: .public); not typing")
            DispatchQueue.main.async { [weak self] in // gcd: after this action list
                self?.syncMode()                     // → switchOff
                self?.send(.typeSkipped(id))
            }
        }
    }

    /// Main queue. Types only for the attempt still in Typed, still locked,
    /// once loginwindow switched to the PIN field (UNLOCK-27). Focus on the
    /// empty secure field: x, Delete, Return. Focus elsewhere in loginwindow:
    /// x only, then Delete and Return only if that x sits alone in the secure
    /// field (UNLOCK-25). Return only ever lands on loginwindow's empty secure
    /// field: it is checked right before.
    private func typeIntoCardField(_ id: UInt64, switched: Bool, waitedMs: Int) {
        guard machine.state == .typed(id), inputMonitor.isLocked else {
            log.info("attempt \(id, privacy: .public) moved on while the card went in; not typing")
            send(.typeSkipped(id))
            return
        }
        guard switched else {
            // Never type into an unchanged field: that is the account password field.
            log.warning("typing:refused reason=field-unchanged attempt=\(id, privacy: .public) ms=\(waitedMs, privacy: .public)")
            log.info("typing:sig \(TypingTarget.signature(), privacy: .public)") // log-ok: AX roles and string lengths only
            send(.typeSkipped(id))
            return
        }
        switch TypingTarget.plan(TypingTarget.observe(sessionLocked: inputMonitor.isLocked)) {
        case .refuse(let reason):
            refuseTyping(id, reason: reason, step: "plan")
        case .direct:
            Self.key(Self.keyX)      // reveal (one dot, for ~30 ms)
            Self.key(Self.keyDelete) // clear it
            submit(id, kind: "direct", waitedMs: waitedMs)
        case .reveal:
            Self.key(Self.keyX)      // reveals the hidden field; the x lands in it
            log.info("typing:reveal attempt=\(id, privacy: .public)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in // gcd: re-observe 200 ms after the reveal, on the main queue
                self?.afterReveal(id, waitedMs: waitedMs)
            }
        }
    }

    /// UNLOCK-25: the x went to a loginwindow element that wasn't the field.
    /// Go on only if focus is now loginwindow's secure field holding that x alone.
    private func afterReveal(_ id: UInt64, waitedMs: Int) {
        guard machine.state == .typed(id), inputMonitor.isLocked else {
            log.info("attempt \(id, privacy: .public) moved on during the reveal; not typing")
            send(.typeSkipped(id))
            return
        }
        if case .refused(let reason) = TypingTarget.submitVerdict(TypingTarget.observe(sessionLocked: inputMonitor.isLocked)) {
            refuseTyping(id, reason: reason, step: "reveal")
            return
        }
        Self.key(Self.keyDelete)
        submit(id, kind: "reveal", waitedMs: waitedMs)
    }

    /// Return submits the empty PIN; the watch's signature is what
    /// authenticates. Pressed only onto loginwindow's enabled, empty secure
    /// field (UNLOCK-24), never onto a button.
    private func submit(_ id: UInt64, kind: String, waitedMs: Int) {
        usleep(100_000)
        if case .refused(let reason) = TypingTarget.verdict(TypingTarget.observe(sessionLocked: inputMonitor.isLocked)) {
            refuseTyping(id, reason: reason, step: "submit")
            return
        }
        Self.key(Self.keyReturn)
        typedAt = Date()
        let total = Int(Date().timeIntervalSince(attemptStartedAt) * 1000)
        log.info("typed throwaway PIN for attempt \(id, privacy: .public) \(total, privacy: .public) ms after input path=\(kind, privacy: .public) (field switched after \(waitedMs, privacy: .public) ms)")
    }

    private func refuseTyping(_ id: UInt64, reason: String, step: String) {
        log.warning("typing:refused reason=\(reason, privacy: .public) step=\(step, privacy: .public) attempt=\(id, privacy: .public)")
        log.info("typing:sig \(TypingTarget.signature(), privacy: .public)") // log-ok: AX roles and string lengths only
        send(.typeSkipped(id))
    }

    // MARK: - Timers

    private func schedule(_ event: LockMachine.Event, after seconds: TimeInterval,
                          in slot: inout DispatchWorkItem?) { // gcd: timer work items are cancelled on state change
        let item = DispatchWorkItem { [weak self] in self?.send(event) } // gcd: machine event on the main queue
        slot?.cancel()
        slot = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item) // gcd: machine timers on the main queue
    }

    private func cancelAttemptTimers() {
        approvalTimer?.cancel(); approvalTimer = nil
        settleTimer?.cancel(); settleTimer = nil
        typedTimer?.cancel(); typedTimer = nil
        cooldownTimer?.cancel(); cooldownTimer = nil
    }

    // MARK: - Attempt logging (UNLOCK-17)

    /// One line per attempt end: outcome, reason code and durations. No names.
    private func logAttemptEnd(before: LockMachine.State, event: LockMachine.Event) {
        let outcomeCode: String
        let id: UInt64
        switch (before, event) {
        case (.approving(let x), .refused(let y)) where x == y:
            outcomeCode = "refused"; id = x
        case (.typed(let x), .typedTimeout(let y)) where x == y:
            outcomeCode = "timed-out"; id = x
        case (.typed(let x), .typeSkipped(let y)) where x == y:
            outcomeCode = "not-typed"; id = x
        case (.signed(let x), .typedTimeout(let y)) where x == y:
            outcomeCode = "timed-out"; id = x
        case (.signed(let x), .unlock):
            outcomeCode = "unlocked"; id = x
        case (.approving(let x), .unlock), (.settling(let x), .unlock), (.typed(let x), .unlock):
            outcomeCode = "unlocked-during-attempt"; id = x
        case (.approving(let x), .switchOff), (.settling(let x), .switchOff):
            outcomeCode = "switch-off"; id = x
        default:
            return
        }
        guard attemptEndLogged.insert(id).inserted else { return }
        let reasonCode = refusalCodes.removeValue(forKey: id) ?? "none"
        let rssi = attemptRssi.removeValue(forKey: id) ?? -127
        let now = Date()
        let totalMs = Int(now.timeIntervalSince(attemptStartedAt) * 1000)
        let approvalMs: Int
        if let result = approvalResult, result.id == id { approvalMs = result.ms }
        else { approvalMs = -1 }
        let typedMs = typedAt.map { Int(now.timeIntervalSince($0) * 1000) } ?? -1
        log.info("attempt id=\(id, privacy: .public) outcome=\(outcomeCode, privacy: .public) code=\(reasonCode, privacy: .public) rssi=\(rssi, privacy: .public) approval=\(approvalMs, privacy: .public)ms total=\(totalMs, privacy: .public)ms typed=\(typedMs, privacy: .public)ms")

        var snap = AgentStateStore.load()
        snap.lastRefusalCode = outcomeCode == "unlocked" ? nil : reasonCode
        if outcomeCode == "unlocked" {
            snap.lastAttemptOutcome = .ready
        } else if reasonCode.contains("paused") {
            snap.lastAttemptOutcome = .paused
        } else if reasonCode == "timeout" || reasonCode == "transport" || reasonCode.hasPrefix("rssi") {
            snap.lastAttemptOutcome = .notNearby
        } else {
            snap.lastAttemptOutcome = .ready
        }
        AgentStateStore.save(snap)
        DistributedNotificationCenter.default().postNotificationName(TokenConstants.agentStateChangedNotification, object: nil, userInfo: nil, deliverImmediately: true)
    }

    /// A short, sanitized reason code — never an error message that might
    /// carry a person's name, a watch name or a Mac name.
    // MARK: - Setup login-link coordination (PAIR-9, PAIR-11)

    /// Runs on `work` so the Agent's own `watchLink` (shared with `AgentXPC`)
    /// gets one approval, signs both certificates, and keeps the BLE link +
    /// approval window open for `ctkbind`'s `signData` call during `sc_auth pair`.
    private func prepareCardCertsOnWorkQueue() {
        guard let dir = try? KeyStore.storageDirectory() else { return }
        let statusURL = dir.appendingPathComponent("card-prep-status.txt")
        let phaseURL = dir.appendingPathComponent(TokenConstants.cardPrepPhaseFileName)
        try? FileManager.default.removeItem(at: phaseURL)
        defer { try? FileManager.default.removeItem(at: phaseURL) }
        do {
            try "watch".write(
                to: dir.appendingPathComponent(TokenConstants.agentModeFileName),
                atomically: true,
                encoding: .utf8,
            )
            link.reloadKey()
            // PAIR-15: reach the watch first, and say so, before asking it to approve.
            guard let connectMs = link.connectNow(scanTimeout: 8.0) else {
                throw WatchRemoteSigner.LinkError.transport("watch not discovered")
            }
            log.info("prepareCardCerts reached watch in \(connectMs, privacy: .public) ms")
            try? "reached\n".write(to: phaseURL, atomically: true, encoding: .utf8)
            try link.approve(macName: macName)
            lastSetupApproveAt = Date()
            let keys = try link.publicKeys()

            let loginName = CertBuilder.name(
                commonName: "WatchUnlock Login",
                organization: "WatchUnlock",
                organizationalUnit: "WatchUnlock",
            )
            let now = Date()
            let notBefore = now.addingTimeInterval(-3600)
            let notAfter = now.addingTimeInterval(10 * 365 * 24 * 3600)

            let loginTBS = CertBuilder.tbsCertificate(
                subject: loginName,
                publicKeyData: keys.key1,
                serial: UInt64.random(in: 1 ... (1 << 48)),
                notBefore: notBefore,
                notAfter: notAfter,
                keyUsage: 0x80,
            )
            let loginSig = try link.sign(loginTBS, algorithm: .ecdsaSignatureMessageX962SHA256)
            guard let pub = try? P256.Signing.PublicKey(x963Representation: keys.key1),
                  let derSig = try? P256.Signing.ECDSASignature(derRepresentation: loginSig),
                  pub.isValidSignature(derSig, for: loginTBS) else {
                try? "err:bad-sig\n".write(to: statusURL, atomically: true, encoding: .utf8)
                return
            }
            let loginCert = CertBuilder.assemble(tbs: loginTBS, signature: loginSig)

            let wrapTBS = CertBuilder.tbsCertificate(
                subject: loginName,
                publicKeyData: keys.key2,
                serial: UInt64.random(in: 1 ... (1 << 48)),
                notBefore: notBefore,
                notAfter: notAfter,
                keyUsage: 0x08,
                issuer: loginName,
            )
            let wrapSig = try link.sign(wrapTBS, algorithm: .ecdsaSignatureMessageX962SHA256)
            let wrapCert = CertBuilder.assemble(tbs: wrapTBS, signature: wrapSig)

            try loginCert.write(to: try KeyStore.watchCertURL(), options: .atomic)
            try wrapCert.write(to: try KeyStore.watchWrapCertURL(), options: .atomic)
            _ = KeyStore.purgeLocalPrivateKeys()

            let hashHex = Insecure.SHA1.hash(data: keys.key1).map { String(format: "%02X", $0) }.joined()
            try? "\(hashHex)\n".write(
                to: dir.appendingPathComponent("login-key-hash.txt"),
                atomically: true,
                encoding: .utf8,
            )
            try? "ok:\(hashHex)\n".write(to: statusURL, atomically: true, encoding: .utf8)
        } catch {
            let code = Self.refusalCode(error)
            log.warning("prepareCardCerts failed code=\(code, privacy: .public)")
            try? "err:\(code)\n".write(to: statusURL, atomically: true, encoding: .utf8)
        }
    }

    private func ensureApprovalFreshOnWorkQueue() {
        guard let dir = try? KeyStore.storageDirectory() else { return }
        let statusURL = dir.appendingPathComponent("approval-fresh-status.txt")
        if link.isConnected && Date().timeIntervalSince(lastSetupApproveAt) < 10.0 {
            try? "ok\n".write(to: statusURL, atomically: true, encoding: .utf8)
            return
        }
        do {
            try link.approve(macName: macName)
            lastSetupApproveAt = Date()
            try? "ok\n".write(to: statusURL, atomically: true, encoding: .utf8)
        } catch {
            let code = Self.refusalCode(error)
            log.warning("ensureApprovalFresh failed code=\(code, privacy: .public)")
            try? "err:\(code)\n".write(to: statusURL, atomically: true, encoding: .utf8)
        }
    }

    private static func refusalCode(_ error: Error) -> String {
        let raw: String
        if let e = error as? WatchRemoteSigner.LinkError {
            switch e {
            case .notPaired: return "not-paired"
            case .rejected(let s): raw = s
            case .unauthenticatedReply(let s):
                if s.contains("not-paired") || s.contains("decrypt") {
                    return "watch-unpaired"
                }
                return "unauth-reply"
            case .badReply: return "bad-reply"
            case .transport: return "transport"
            }
        } else { return "other" }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-:"))
        let scalars = raw.unicodeScalars.filter { allowed.contains($0) }.prefix(24)
        let code = String(String.UnicodeScalarView(scalars))
        return code.isEmpty ? "rejected" : code
    }

    /// UNLOCK-25, -27: with the card in, loginwindow hides the field until a
    /// key is pressed, and only a character key reveals it cleanly: it lands in
    /// the field. Return or an arrow key while it is hidden presses
    /// loginwindow's password help button, which opens the reset-password
    /// panel (2026-12-02). So x always goes first, then Delete, then Return.
    private static let keyX: CGKeyCode = 7       // kVK_ANSI_X
    private static let keyDelete: CGKeyCode = 51 // kVK_Delete
    private static let keyReturn: CGKeyCode = 36 // kVK_Return

    static func key(_ code: CGKeyCode) {
        let src = CGEventSource(stateID: .hidSystemState)
        CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)?.post(tap: .cghidEventTap)
        usleep(15_000)
        CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)?.post(tap: .cghidEventTap)
        usleep(15_000)
    }

    /// Seconds since the last real keyboard/mouse event (IOHIDSystem HIDIdleTime).
    static func hidIdleSeconds() -> Double {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        defer { IOObjectRelease(service) }
        guard service != 0,
              let v = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber else { return .infinity }
        return v.doubleValue / 1_000_000_000
    }
}
