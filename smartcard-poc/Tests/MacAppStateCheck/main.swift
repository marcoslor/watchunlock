import Foundation

private var failures = 0
private var passCount = 0

private func check(_ ok: Bool, _ caseId: String) {
    if ok {
        passCount += 1
        print("PASS \(caseId)")
    } else {
        print("FAIL \(caseId)")
        failures += 1
    }
}

// MARK: - RangePolicy (RANGE-2, RANGE-3, RANGE-4)

check(RssiPolicy.computeBaseline(samples: [-50, -51, -52, -49, -50, -51, -52]) == nil,
      "fewer than 8 samples gives nil baseline (RANGE-2)")
check(RssiPolicy.computeThreshold(baseline: nil, setting: .room) == -70,
      "fallback threshold with <8 samples is -70 dBm (RANGE-2)")
check(RssiPolicy.computeBaseline(samples: [-45, -47, -46, -50, -47, -48, -44, -49]) == -47,
      "median of >=8 samples computes baseline (RANGE-2)")
check(RssiPolicy.computeThreshold(baseline: -47, setting: .room) == -64,
      "keyboard -47 with Room (17 dB) gives -64 dBm (RANGE-2, RANGE-4)")
check(RssiPolicy.computeThreshold(baseline: -47, setting: .close) == -62,
      "keyboard -47 with Close (12 dB) clamps to -62 dBm (RANGE-2, RANGE-4)")
check(RssiPolicy.computeThreshold(baseline: -47, setting: .wide) == -69,
      "keyboard -47 with Wide (22 dB) gives -69 dBm (RANGE-4)")
check(RssiPolicy.computeThreshold(baseline: -65, setting: .wide) == -75,
      "weak baseline with Wide clamps at -75 dBm (RANGE-2, CONV-WU-04)")

check(RssiPolicy.needsSecondRead(firstRssi: -68, threshold: -70) == true,
      "within 5 dB triggers second RSSI read (RANGE-3)")
check(RssiPolicy.needsSecondRead(firstRssi: -55, threshold: -70) == false,
      "far above threshold skips second RSSI read (RANGE-3)")
check(RssiPolicy.needsSecondRead(firstRssi: -127, threshold: -70) == false,
      "sentinel -127 does not trigger second read (RANGE-3)")
let avgPass = RssiPolicy.isInRange(firstRssi: -71, secondRssi: -68, threshold: -70)
check(avgPass.allowed == true && avgPass.effectiveRssi == -70,
      "borderline average rounds down and passes at threshold (RANGE-3)")
let avgFail = RssiPolicy.isInRange(firstRssi: -71, secondRssi: -70, threshold: -70)
check(avgFail.allowed == false && avgFail.effectiveRssi == -71,
      "borderline average below threshold refuses (RANGE-3)")

// MARK: - MenuBarState (MAC-1, MAC-7, DESIGN.md §1)

let now: TimeInterval = 1_000_000
check(MenuBarState.derive(
    axTrusted: true, cardNeedsRepair: false, scAuthMissing: false,
    lastReachableAt: now - 60, now: now,
    unlockWithWatchOn: true, watchPaused: false, lastAttemptNotNearby: false
) == .ready, "all clear derives Ready (MAC-1)")

check(MenuBarState.derive(
    axTrusted: false, cardNeedsRepair: false, scAuthMissing: false,
    lastReachableAt: now - 60, now: now,
    unlockWithWatchOn: false, watchPaused: true, lastAttemptNotNearby: true
) == .needsAttention([.accessibilityOff]), "Needs attention beats Paused and Not nearby (MAC-1, MAC-7)")

check(MenuBarState.derive(
    axTrusted: true, cardNeedsRepair: true, scAuthMissing: true,
    lastReachableAt: now - (25 * 3600), now: now,
    unlockWithWatchOn: true, watchPaused: false, lastAttemptNotNearby: false
) == .needsAttention([.certificatesMissing, .scAuthMissing, .watchUnreachableOver24h]),
      "MAC-7 collects missing certificates, missing login link and >24h unreachable reasons")

check(MenuBarState.derive(
    axTrusted: true, cardNeedsRepair: false, scAuthMissing: false,
    lastReachableAt: now - 60, now: now,
    unlockWithWatchOn: true, watchPaused: true, lastAttemptNotNearby: true
) == .paused, "Paused beats Not nearby (MAC-1)")

check(MenuBarState.derive(
    axTrusted: true, cardNeedsRepair: false, scAuthMissing: false,
    lastReachableAt: now - 60, now: now,
    unlockWithWatchOn: false, watchPaused: false, lastAttemptNotNearby: false
) == .paused, "Unlock with Watch off derives Paused (MAC-2)")

check(MenuBarState.derive(
    axTrusted: true, cardNeedsRepair: false, scAuthMissing: false,
    lastReachableAt: now - 60, now: now,
    unlockWithWatchOn: true, watchPaused: false, lastAttemptNotNearby: true
) == .notNearby, "unreachable/RSSI attempt derives Not nearby (MAC-1)")

check(MenuBarState.ready.sfSymbolName == "lock.open"
      && MenuBarState.notNearby.sfSymbolName == "lock"
      && MenuBarState.paused.sfSymbolName == "lock.slash"
      && MenuBarState.needsAttention([.accessibilityOff]).sfSymbolName == "lock.trianglebadge.exclamationmark",
      "menu bar symbols match DESIGN.md §1")

// MARK: - MacPairingMachine (PAIR-1, PAIR-2, PAIR-6)

var pair = MacPairingMachine()
check(pair.handle(.start(bluetoothAuthorized: false)) == .bluetoothDenied
      && pair.primaryMessage == "WatchUnlock needs Bluetooth to talk to your watch",
      "denied Bluetooth stops at PAIR-1 message")
check(pair.handle(.tryAgain(bluetoothAuthorized: true)) == .lookingForWatch,
      "Try Again after Bluetooth grant scans")
check(pair.handle(.codeReceived(code: "123456", watchName: "Galaxy Watch")) == .codeShown(code: "123456", watchName: "Galaxy Watch")
      && pair.primaryMessage == "Tap ✓ on your watch if it shows the same code.",
      "PAIR-2 code screen copy")
check(pair.handle(.declined) == .declined
      && pair.primaryMessage == "Pairing was declined on your watch.",
      "PAIR-6 declined copy")
check(pair.handle(.tryAgain(bluetoothAuthorized: true)) == .lookingForWatch
      && pair.handle(.timedOut) == .timedOut
      && pair.primaryMessage == "Nobody confirmed in time. Try again.",
      "PAIR-6 timeout copy")

// MARK: - SetupStepMachine (MAC-4, MAC-5, MAC-9)

var setup = SetupStepMachine()
check(setup.handle(.advance) == .watchApp && setup.canGoBack, "Welcome -> Watch app allows Back")
check(setup.handle(.advance) == .pair && setup.canGoBack, "Pair allows Back before success")
check(setup.handle(.back) == .watchApp, "Back from Pair returns to Watch app")
_ = setup.handle(.advance)
check(setup.handle(.pairSucceeded) == .loginLink && !setup.canGoBack, "Back disabled once Pair succeeds (MAC-4)")
check(setup.handle(.loginLinkSucceeded) == .typing, "Login link -> Allow typing")
check(setup.handle(.accessibilityGranted) == .tryIt, "Allow typing -> Try it (MAC-5)")
check(setup.handle(.unlockedByWatch) == .done, "Try it -> You're set on unlock (MAC-9)")

var skipSetup = SetupStepMachine(step: .tryIt, pairCompleted: true)
check(skipSetup.handle(.skipTryIt) == .done, "Skip ends setup without Try it unlock (MAC-9)")

// MARK: - Setup window step indicator and copy (MAC-19, UX.md §5)

typealias SetupStep = SetupStepMachine.Step
check(SetupStep.numberedCount == 6
      && SetupStep.allCases.filter { $0.number != nil }.count == 6
      && SetupStep.allCases.compactMap(\.number) == [1, 2, 3, 4, 5, 6],
      "setup numbers its six steps 1 to 6 in order (MAC-19)")
check(SetupStep.welcome.progressLabel == "Step 1 of 6"
      && SetupStep.pair.progressLabel == "Step 3 of 6"
      && SetupStep.tryIt.progressLabel == "Step 6 of 6",
      "step indicator reads \"Step N of 6\" (MAC-19)")
check(SetupStep.done.number == nil && SetupStep.done.progressLabel == nil,
      "You're set has no step number (MAC-19)")
check(SetupStep.welcome.heading == "Unlock your Mac with your watch"
      && SetupStep.watchApp.heading == "Get the watch app"
      && SetupStep.pair.heading == "Pair your watch"
      && SetupStep.loginLink.heading == "Link to your login"
      && SetupStep.typing.heading == "Allow typing"
      && SetupStep.tryIt.heading == "Try it"
      && SetupStep.done.heading == "You're set",
      "each setup step's title is UX.md §5's (MAC-19)")
check(SetupStep.welcome.summary == "Touch your Mac while you wear your watch. Your watch approves, and your Mac unlocks."
      && SetupStep.watchApp.summary == "Install WatchUnlock on your watch from a computer."
      && SetupStep.pair.summary == "Open WatchUnlock on your watch and tap Pair a Mac."
      && SetupStep.loginLink.summary == "Approve on your watch, then enter your Mac password once to add your watch as a way to unlock."
      && SetupStep.typing.summary == "After your watch approves, WatchUnlock types a placeholder PIN on the lock screen. macOS calls this Accessibility."
      && SetupStep.tryIt.summary == "Lock your Mac with ⌃⌘Q, then press any key."
      && SetupStep.done.summary == "Touch your locked Mac while wearing your unlocked watch to unlock it.",
      "each setup step's one line is UX.md §5's (MAC-19)")
// PAIR-13: after Remove Watch or Reset the pairing screen starts over; a remembered
// "Paired" never blocks a new pairing (2026-12-02: setup showed "Paired with …" and no way on).
var pairAgain = MacPairingMachine()
_ = pairAgain.handle(.start(bluetoothAuthorized: true))
_ = pairAgain.handle(.codeReceived(code: "123456", watchName: "Galaxy Watch"))
check(pairAgain.handle(.confirmed(watchName: "Galaxy Watch")) == .paired(watchName: "Galaxy Watch"), "PAIR-13: setup pairs")
check(pairAgain.handle(.start(bluetoothAuthorized: true)) == .paired(watchName: "Galaxy Watch"), "PAIR-13: start alone leaves a finished pairing as it is")
check(pairAgain.handle(.reset) == .idle && pairAgain.primaryMessage == nil, "PAIR-13: reset clears a finished pairing")
check(pairAgain.handle(.start(bluetoothAuthorized: true)) == .lookingForWatch, "PAIR-13: after reset, pairing starts again")
check(pairAgain.handle(.reset) == .idle, "PAIR-13: reset also stops a search")

// PAIR-14: the Pair step looks for the watch until it pairs or the person leaves the step.
// (2026-12-02: the Mac reached the watch before Pair a Mac was open, got pair:closed and gave up.)
typealias PS = PairingSearch
check(PS.keepsLooking(after: .notFound), "PAIR-14: no watch in range yet keeps looking")
check(PS.keepsLooking(after: .connectFailed), "PAIR-14: a dropped or refused connection keeps looking")
check(PS.keepsLooking(after: .watchRejected("pair:closed")), "PAIR-14: a watch that isn't showing Pair a Mac yet keeps looking")
check(!PS.keepsLooking(after: .watchRejected("auth:version")), "PAIR-14: a watch app too old or new stops with Could not connect")
check(!PS.keepsLooking(after: .badReply), "PAIR-14: a garbled reply stops with Could not connect")
check(PS.retryDelay(after: .watchRejected("pair:closed")) >= 2 && PS.retryDelay(after: .connectFailed) >= 2,
      "PAIR-14: it waits between tries so it doesn't keep the watch's radio busy")
check(PS.scanSlice > 0 && PS.scanSlice <= 15, "PAIR-14: each scan is short, so leaving the step stops the search quickly")

var pairLooking = MacPairingMachine()
_ = pairLooking.handle(.start(bluetoothAuthorized: true))
check(SetupStep.pair.summary == pairLooking.primaryMessage,
      "Pair's line matches the pairing machine's looking-for-watch copy (MAC-19, PAIR-2)")

// Combinatorial quit / process-reset reconciliation checks (MAC-4, MAC-7)
var unpairedDone = SetupStepMachine(step: .done, pairCompleted: true)
check(unpairedDone.handle(.reconcile(.init(
    isPaired: false, certificatesSaved: false, scAuthLinked: false, axTrusted: true, unlockedSinceTryItBegan: false
))) == .welcome && !unpairedDone.pairCompleted,
      "reconcile heals stale .done with deleted session key back to .welcome instead of showing You're set (MAC-4)")

var unpairedTyping = SetupStepMachine(step: .typing, pairCompleted: true)
check(unpairedTyping.handle(.reconcile(.init(
    isPaired: false, certificatesSaved: false, scAuthLinked: false, axTrusted: false, unlockedSinceTryItBegan: false
))) == .pair && unpairedTyping.canGoBack,
      "reconcile heals mid-setup step with missing session key back to .pair with Back re-enabled (MAC-4)")

var crashedAfterPair = SetupStepMachine(step: .pair, pairCompleted: false)
check(crashedAfterPair.handle(.reconcile(.init(
    isPaired: true, certificatesSaved: false, scAuthLinked: false, axTrusted: false, unlockedSinceTryItBegan: false
))) == .loginLink && crashedAfterPair.pairCompleted,
      "reconcile advances .pair to .loginLink if session key was saved before crash (MAC-4)")

var quitDuringScAuth = SetupStepMachine(step: .loginLink, pairCompleted: true)
check(quitDuringScAuth.handle(.reconcile(.init(
    isPaired: true, certificatesSaved: true, scAuthLinked: true, axTrusted: false, unlockedSinceTryItBegan: false
))) == .typing,
      "reconcile advances .loginLink to .typing when certificates and sc_auth completed before quit (MAC-4)")

var revokedAxOnTryIt = SetupStepMachine(step: .tryIt, pairCompleted: true)
check(revokedAxOnTryIt.handle(.reconcile(.init(
    isPaired: true, certificatesSaved: true, scAuthLinked: true, axTrusted: false, unlockedSinceTryItBegan: false
))) == .typing,
      "reconcile steps .tryIt back to .typing when Accessibility was revoked while quit (MAC-4, MAC-5)")

var lostLinkOnTryIt = SetupStepMachine(step: .tryIt, pairCompleted: true)
check(lostLinkOnTryIt.handle(.reconcile(.init(
    isPaired: true, certificatesSaved: true, scAuthLinked: false, axTrusted: true, unlockedSinceTryItBegan: false
))) == .loginLink,
      "reconcile steps .tryIt back to .loginLink when sc_auth link is missing (MAC-4)")

var wipedDefaultsInstalled = SetupStepMachine(step: .welcome, pairCompleted: false)
check(wipedDefaultsInstalled.handle(.reconcile(.init(
    isPaired: true, certificatesSaved: true, scAuthLinked: true, axTrusted: true, unlockedSinceTryItBegan: false
))) == .done,
      "reconcile recognizes complete installation even if UserDefaults was cleared (MAC-4)")

// MAC-2, UNLOCK-26: the card is out between attempts, so the saved
// certificates and the sc_auth pairing are the login link, not the card.
var tryItCardOut = SetupStepMachine(step: .tryIt, pairCompleted: true)
check(tryItCardOut.handle(.reconcile(.init(
    isPaired: true, certificatesSaved: true, scAuthLinked: true, axTrusted: true, unlockedSinceTryItBegan: false
))) == .tryIt,
      "reconcile keeps Try it while the card is out between attempts (MAC-2, MAC-4, UNLOCK-26)")
var doneNoCerts = SetupStepMachine(step: .done, pairCompleted: true)
check(doneNoCerts.handle(.reconcile(.init(
    isPaired: true, certificatesSaved: false, scAuthLinked: true, axTrusted: true, unlockedSinceTryItBegan: false
))) == .done,
      "reconcile leaves Done to MAC-7 when the certificates are missing (MAC-7)")

check(MenuBarState.derive(
    axTrusted: true, cardNeedsRepair: false, scAuthMissing: false, watchUnpaired: true,
    lastReachableAt: now - 60, now: now,
    unlockWithWatchOn: true, watchPaused: false, lastAttemptNotNearby: false
) == .needsAttention([.watchUnpaired]),
      "watch rejecting auth as unpaired derives Needs attention (MAC-7, UX.md §6)")

check(LoginLinkMachine.Failure.fromWatchReason("unauth-reply") == .watchUnpaired,
      "LoginLinkMachine maps unauthenticated watch reply to .watchUnpaired guidance")

// MARK: - WatchName suffix stripping (UX.md §2, PROTOCOL.md)

check(WatchName.strippingBluetoothSuffix("Galaxy Watch8 Classic (A1B2)") == "Galaxy Watch8 Classic",
      "strips trailing 4-hex Bluetooth suffix from watch name")
check(WatchName.strippingBluetoothSuffix("Galaxy Watch (Pro)") == "Galaxy Watch (Pro)",
      "keeps non-hex parenthetical suffix in watch name")

// MARK: - SetupCalibrationMachine (RANGE-1, RANGE-2, PAIR-9, MAC-9)

var cal = SetupCalibrationMachine()
check(cal.handle(.stepChanged(.welcome, isPaired: false)) == [] && cal.state == .idle,
      "calibration stays idle on Welcome")
check(cal.handle(.stepChanged(.loginLink, isPaired: true)) == [.stopSamplerAndDisconnect]
      && cal.state == .pausedForAgent(samples: []),
      "entering Login Link pauses setup sampler so WatchUnlockAgent owns BLE exclusively (PAIR-9)")
check(cal.handle(.loginLinkFailed) == [] && cal.state == .pausedForAgent(samples: []),
      "failed Login Link stays paused on Login Link step for retry")
check(cal.handle(.stepChanged(.typing, isPaired: true)) == [.startSampler]
      && cal.state == .sampling(samples: []),
      "advancing to Allow Typing starts silent RSSI sampler (RANGE-1)")
for s in [-46, -48, -47, -49, -45, -47, -48, -46, -47] {
    _ = cal.handle(.sampleRecorded(s))
}
check(cal.sampleCount == 9, "calibration records 9 RSSI samples during Allow Typing (RANGE-1)")
let tryItActions = cal.handle(.stepChanged(.tryIt, isPaired: true))
check(tryItActions == [.stopSamplerAndDisconnect, .persistCalibration(samples: [-46, -48, -47, -49, -45, -47, -48, -46, -47], setting: .room)]
      && cal.state == .calibrated(threshold: -64, sampleCount: 9),
      "entering Try it disconnects setup BLE sampler AND persists calibrated -64 dBm threshold before unlock test (MAC-9, RANGE-2)")
check(cal.handle(.stepChanged(.done, isPaired: true)) == [],
      "once calibrated, advancing to Done does not reopen sampler")
check(cal.handle(.reset) == [] && cal.state == .idle,
      "reset returns calibration machine to idle")

// MARK: - LoginLinkMachine (PAIR-9, PAIR-10, PAIR-11)

var loginLink = LoginLinkMachine()
check(loginLink.handle(.start) == [.pauseSetupSampler, .prepareCardViaAgent]
      && loginLink.isBusy && loginLink.state == .reachingWatch,
      "LoginLink start pauses setup sampler and prepares card via Agent (PAIR-9)")
// PAIR-15: "approve on your watch" only once the request reached the watch
// (2026-12-02: the Mac never found the watch, and the window said it was
// waiting for an approval the watch never showed).
check(loginLink.progressMessage == "Looking for your watch… Keep WatchUnlock open on it, near your Mac.",
      "PAIR-15: before the agent reaches the watch, setup says it is looking for it")
check(loginLink.handle(.watchReached) == [] && loginLink.state == .approvingOnWatch && loginLink.isBusy
      && loginLink.progressMessage == "Approve on your watch.",
      "PAIR-15: once the agent reached the watch, setup asks to approve on it")
check(loginLink.handle(.watchReached) == [] && loginLink.state == .approvingOnWatch,
      "PAIR-15: a second watchReached changes nothing")
check(loginLink.handle(.start) == [], "duplicate start while busy is ignored")
check(loginLink.handle(.cardPrepFailed(.fromWatchReason("gate:keyguard-locked"))) == [.dropAgentSetupLink]
      && loginLink.errorMessage == "Unlock your watch first, then try again."
      && loginLink.primaryButtonTitle == "Try Again",
      "locked watch during card prep drops setup link and shows unlock-watch guidance")
check(loginLink.handle(.start) == [.pauseSetupSampler, .prepareCardViaAgent] && loginLink.state == .reachingWatch,
      "Try Again restarts LoginLink from failed state, looking for the watch again")
var unreachable = LoginLinkMachine()
_ = unreachable.handle(.start)
check(unreachable.handle(.cardPrepFailed(.watchUnreachable)) == [.dropAgentSetupLink]
      && unreachable.state == .failed(.watchUnreachable),
      "PAIR-15: not finding the watch fails from looking, without ever asking to approve")
var linkIdle = LoginLinkMachine()
check(linkIdle.handle(.watchReached) == [] && linkIdle.state == .idle, "PAIR-15: watchReached while idle is ignored")
check(loginLink.handle(.cardPrepared(hashHex: "AABBCC")) == [.removeCard, .promptAdminScAuthPair(hashHex: "AABBCC")]
      && loginLink.state == .waitingForAdminPassword(hashHex: "AABBCC"),
      "prepared certificates take the card out, then open the admin sc_auth pair prompt (MAC-16, PAIR-9, PAIR-11)")
check(loginLink.handle(.adminCancelled) == [.dropAgentSetupLink, .rollbackCardRegistration]
      && loginLink.state == .failed(.adminCancelled),
      "cancelled admin prompt drops link and rolls back card registration (PAIR-10)")
_ = loginLink.handle(.start)
_ = loginLink.handle(.cardPrepared(hashHex: "AABBCC"))
check(loginLink.handle(.adminFailed("error 255")) == [.dropAgentSetupLink, .rollbackCardRegistration]
      && loginLink.errorMessage == "error 255",
      "failed admin command rolls back card registration (PAIR-10)")
_ = loginLink.handle(.start)
_ = loginLink.handle(.cardPrepared(hashHex: "AABBCC"))
check(loginLink.handle(.adminSucceeded) == [.dropAgentSetupLink, .removeCard, .advanceSetupStep]
      && loginLink.state == .linked && !loginLink.isBusy,
      "succeeded admin command drops setup link, leaves the card out and advances setup step (PAIR-9, UNLOCK-26)")

// MARK: - MaintenanceMachine (MAC-6, MAC-7, MAC-16, MAC-17)

typealias MJob = MaintenanceMachine.Job
let linked = MaintenanceMachine.Reality(loginKeyHash: "AABB", scAuthPaired: true, certificatesSaved: true)
let unlinked = MaintenanceMachine.Reality(loginKeyHash: "AABB", scAuthPaired: false, certificatesSaved: true)
let noCerts = MaintenanceMachine.Reality(loginKeyHash: nil, scAuthPaired: false, certificatesSaved: false)

/// A machine already waiting on the admin prompt for `job`.
func waiting(_ job: MJob) -> MaintenanceMachine {
    var m = MaintenanceMachine()
    _ = m.handle(.start(job, job == .repair ? unlinked : linked))
    return m
}

// Starting each job. The card always goes out first (MAC-16).
var m1 = MaintenanceMachine()
check(m1.handle(.start(.repair, unlinked)) == [.removeCard, .registerAgent, .runScAuthPair(hashHex: "AABB")]
      && m1.state == .waitingForAdmin(.repair) && m1.isBusy,
      "Repair with the login link missing takes the card out, then re-runs sc_auth pair (MAC-7, MAC-16)")
var m2 = MaintenanceMachine()
check(m2.handle(.start(.repair, linked)) == [.removeCard, .registerAgent]
      && m2.state == .finished(.repaired) && m2.message(for: .repair) == "The login link is in place.",
      "Repair with the login link in place opens no admin prompt and leaves the card out (MAC-7, UNLOCK-26)")
var m3 = MaintenanceMachine()
check(m3.handle(.start(.repair, noCerts)) == [.removeCard]
      && m3.state == .finished(.repairNeedsNewPairing)
      && m3.message(for: .repair) == "This Mac no longer has your watch's certificates. Remove the watch and pair it again.",
      "Repair without the certificates asks for a new pairing (MAC-7)")
var m4 = MaintenanceMachine()
check(m4.handle(.start(.removeWatch, linked)) == [.removeCard, .runScAuthUnpair(hashHex: "AABB")]
      && m4.state == .waitingForAdmin(.removeWatch),
      "Remove Watch takes the card out and unpairs sc_auth before deleting anything (MAC-16, MAC-17)")
var m5 = MaintenanceMachine()
check(m5.handle(.start(.removeWatch, unlinked)) == [.removeCard, .deleteWatchState]
      && m5.state == .finished(.watchRemoved),
      "Remove Watch with no sc_auth pairing needs no admin prompt (MAC-17)")
var m5b = MaintenanceMachine()
check(m5b.handle(.start(.removeWatch, noCerts)) == [.removeCard, .deleteWatchState]
      && m5b.state == .finished(.watchRemoved),
      "Remove Watch with no login key hash at all deletes local state (MAC-17)")
var m6 = MaintenanceMachine()
check(m6.handle(.start(.resetApp, linked)) == [.removeCard, .runScAuthUnpair(hashHex: "AABB")]
      && m6.state == .waitingForAdmin(.resetApp) && !m6.didReset,
      "Reset takes the card out and unpairs sc_auth before deleting anything (MAC-6, MAC-16)")
var m7 = MaintenanceMachine()
check(m7.handle(.start(.resetApp, unlinked)) == [.removeCard, .deleteAllLocalState]
      && m7.didReset && m7.message(for: .resetApp) == "WatchUnlock was reset. To uninstall it, move it to the Trash, and remove WatchUnlock from your watch.",
      "Reset with no sc_auth pairing deletes everything with no admin prompt (MAC-6)")

// The admin prompt's three answers, for each job that opens one.
for job in [MJob.repair, .removeWatch, .resetApp] {
    var ok = waiting(job)
    let expectedOK: [MaintenanceMachine.Action] =
        job == .repair ? [] : job == .removeWatch ? [.deleteWatchState] : [.deleteAllLocalState]
    let expectedOutcome: MaintenanceMachine.Outcome =
        job == .repair ? .repaired : job == .removeWatch ? .watchRemoved : .appReset
    check(ok.handle(.adminSucceeded) == expectedOK && ok.state == .finished(expectedOutcome) && !ok.isBusy,
          "\(job): admin succeeded, then local state goes (MAC-6, MAC-17)")

    var cancelled = waiting(job)
    check(cancelled.handle(.adminCancelled) == [] && cancelled.state == .finished(.cancelled(job)),
          "\(job): admin cancelled deletes nothing (MAC-6, MAC-17)")

    var failed = waiting(job)
    check(failed.handle(.adminFailed("macOS could not update the login link (error 1).")) == []
          && failed.state == .finished(.failed(job, "macOS could not update the login link (error 1).")),
          "\(job): admin failed deletes nothing (MAC-6, MAC-17)")

    var busy = waiting(job)
    for other in [MJob.repair, .removeWatch, .resetApp] {
        check(busy.handle(.start(other, linked)) == [] && busy.state == .waitingForAdmin(job),
              "\(job): a second \(other) while the prompt is open is ignored")
    }
    var reset = waiting(job)
    check(reset.handle(.clear) == [] && reset.state == .idle, "\(job): clear while waiting returns to idle")
}

check(MaintenanceMachine.Outcome.cancelled(.repair).message == "Repair cancelled. Nothing was changed."
      && MaintenanceMachine.Outcome.cancelled(.removeWatch).message == "Remove Watch cancelled. Nothing was removed."
      && MaintenanceMachine.Outcome.cancelled(.resetApp).message == "Reset cancelled. Nothing was removed."
      && MaintenanceMachine.Outcome.failed(.removeWatch, "macOS could not update the login link (error 1).").message
          == "macOS could not update the login link (error 1). Nothing was removed."
      && MaintenanceMachine.Outcome.failed(.repair, "macOS could not update the login link (error 1).").message
          == "macOS could not update the login link (error 1). Nothing was changed.",
      "cancelled and failed admin prompts say plainly that nothing changed (MAC-17, CONV-WU-08)")

// Admin answers with no prompt open are ignored, in idle and finished.
for event in [MaintenanceMachine.Event.adminSucceeded, .adminCancelled, .adminFailed("x")] {
    var idle = MaintenanceMachine()
    check(idle.handle(event) == [] && idle.state == .idle, "idle ignores \(event)")
    var done = MaintenanceMachine()
    _ = done.handle(.start(.repair, linked))
    check(done.handle(event) == [] && done.state == .finished(.repaired), "finished ignores \(event)")
}

// A finished job can start again, and messages belong to their own job.
var again = MaintenanceMachine()
_ = again.handle(.start(.resetApp, linked))
_ = again.handle(.adminCancelled)
check(again.message(for: .resetApp) == "Reset cancelled. Nothing was removed."
      && again.message(for: .repair) == nil && again.message(for: .removeWatch) == nil,
      "an outcome's message shows only under its own job")
check(again.handle(.start(.resetApp, linked)) == [.removeCard, .runScAuthUnpair(hashHex: "AABB")]
      && again.state == .waitingForAdmin(.resetApp),
      "Reset can be tried again after a cancel (MAC-6)")

// The pair command takes the card in only inside the admin shell, and out again
// whatever sc_auth answers (MAC-16, UNLOCK-26).
let pairCmd = TokenConstants.scAuthAdminShellCommand(
    verb: "pair", user: "alice", uid: 501, hashHex: "A1B2C3D4E5F60718293A4B5C6D7E8F9012345678",
    preApproveExecutablePath: "/Applications/WatchUnlock.app/Contents/MacOS/WatchUnlock",
)
let cardOnAt = pairCmd.range(of: "--card-on")?.lowerBound
let approvalAt = pairCmd.range(of: "--ensure-agent-approval")?.lowerBound
let pairAt = pairCmd.range(of: "/usr/sbin/sc_auth pair")?.lowerBound
let cardOffAt = pairCmd.range(of: "--card-off")?.lowerBound
check(cardOnAt != nil && approvalAt != nil && pairAt != nil && cardOffAt != nil
      && cardOnAt! < approvalAt! && approvalAt! < pairAt! && pairAt! < cardOffAt!
      && pairCmd.hasSuffix("exit $rc"),
      "admin pair command: card on, approval, sc_auth pair, card off, then sc_auth's exit status (MAC-16)")
let unpairCmd = TokenConstants.scAuthAdminShellCommand(
    verb: "unpair", user: "alice", uid: 501, hashHex: "A1B2C3D4E5F60718293A4B5C6D7E8F9012345678",
)
check(!unpairCmd.contains("--card-on"), "admin unpair command never takes the card in (MAC-16)")

// MARK: - LockInputMonitorMachine (UNLOCK-1, UNLOCK-13, UNLOCK-14)

var monitor = LockInputMonitorMachine()
check(monitor.handle(.poll(now: 100.0, hidIdle: 0.05, displayAsleep: false)) == [],
      "unlocked monitor emits no triggers on poll")
check(monitor.handle(.screenLocked(now: 100.0, hidIdle: 0.02, displayAsleep: false)) == []
      && monitor.isLocked,
      "screenLocked enters locked state without firing on Ctrl+Cmd+Q keydown")
check(monitor.handle(.poll(now: 100.20, hidIdle: 0.04, displayAsleep: false)) == [],
      "key-up within 0.35s post-lock grace does not false-trigger unlock")
// User releases Ctrl+Cmd+Q; idle climbs to 0.45s, then user taps Space at t=100.65s (<1.5s after lock!).
_ = monitor.handle(.poll(now: 100.55, hidIdle: 0.45, displayAsleep: false))
check(monitor.handle(.poll(now: 100.65, hidIdle: 0.03, displayAsleep: false)) == [.userInput],
      "pressing any key 0.65s after Ctrl+Cmd+Q fires userInput without 1.5s dead zone (MAC-9, UNLOCK-1)")
check(monitor.handle(.poll(now: 100.75, hidIdle: 0.03, displayAsleep: false)) == [],
      "held key repeat does not emit duplicate userInput before quiet re-arm")
_ = monitor.handle(.poll(now: 101.20, hidIdle: 0.40, displayAsleep: true))
check(monitor.handle(.poll(now: 102.00, hidIdle: 1.20, displayAsleep: false)) == [.displayWoke],
      "display waking while locked emits displayWoke (UNLOCK-13)")
check(monitor.handle(.poll(now: 132.50, hidIdle: 31.7, displayAsleep: false)) == [.idleTimeout30s],
      "30s without input while locked emits idleTimeout30s (UNLOCK-14)")
check(monitor.handle(.screenUnlocked) == [] && !monitor.isLocked,
      "screenUnlocked returns monitor to unlocked")

// MARK: - WatchRequestRetryMachine (PROTOCOL.md)

var retry1 = WatchRequestRetryMachine()
check(retry1.handle(.attemptFailed(.transport)) == .disconnectAndRetry
      && retry1.state == .retryingAfterReconnect,
      "first transport failure disconnects and retries once")
check(retry1.handle(.attemptFailed(.transport)) == .rethrowError
      && retry1.state == .failed,
      "second transport failure rethrows without infinite loop")

var retry2 = WatchRequestRetryMachine()
check(retry2.handle(.attemptFailed(.unauthenticatedAuthError)) == .reloadKeysAndRetry
      && retry2.state == .retryingAfterKeyReload,
      "unauthenticated auth:* error reloads keychain keys once")
check(retry2.handle(.attemptSucceeded) == .returnSuccess && retry2.state == .succeeded,
      "retry succeeding after key reload returns success")

var retry3 = WatchRequestRetryMachine()
check(retry3.handle(.attemptFailed(.rejectedOrOther)) == .rethrowError,
      "authenticated gate refusal surfaces immediately without retry")

// MARK: - BleLinkMachine (BLE central lifecycle)

var ble = BleLinkMachine()
check(ble.handle(.scanRequested(centralCreated: false, isPoweredOn: false)) == [.createCentralManager]
      && ble.state == .waitingForPowerOn(scanRequested: true),
      "first scan creates CBCentralManager and waits for powerOn")
check(ble.handle(.centralStateChangedToPoweredOn) == [.startCoreBluetoothScan]
      && ble.state == .scanning,
      "powerOn starts queued scan immediately")
check(ble.handle(.peripheralDiscovered) == [.stopCoreBluetoothScan, .completeScanWithPeripheral]
      && ble.state == .idle,
      "peripheral discovery stops scan and returns peripheral")
check(ble.handle(.connectRequested) == [.connectPeripheral] && ble.state == .connecting,
      "connectRequested enters connecting")
check(ble.handle(.didConnect) == [.discoverWatchService] && ble.state == .discoveringServices,
      "didConnect discovers WatchUnlock GATT service")
check(ble.handle(.servicesDiscovered(foundWatchService: true)) == [.discoverAllCharacteristics]
      && ble.state == .discoveringCharacteristics,
      "service found discovers characteristics")
check(ble.handle(.characteristicsDiscovered(allRequiredFound: true)) == [.completePrepareSuccess]
      && ble.isReady,
      "all characteristics found marks BLE link ready")
check(ble.handle(.disconnectRequested) == [.cancelPeripheralConnection] && !ble.isReady,
      "disconnectRequested cancels peripheral connection and clears ready state")

var bleDenied = BleLinkMachine()
_ = bleDenied.handle(.scanRequested(centralCreated: false, isPoweredOn: false))
check(bleDenied.handle(.centralStateChangedUnavailable(.unauthorized)) == [.failScan(.unauthorized)]
      && bleDenied.state == .bluetoothUnavailable(.unauthorized),
      "unauthorized Bluetooth fails queued scan with .unauthorized")


// MAC-22: one app mode, derived from the setup machine, decides every surface,
// so the menu bar, Settings, the window on open and quitting can't disagree
// (2026-12-02: setup showed Step 1 while the menu bar said "Watch: Ready").
for step in SetupStepMachine.Step.allCases {
    for paired in [false, true] {
        let mode = AppMode(setupStep: step, isPaired: paired)
        check(mode == ((step == .done && paired) ? .ready : .settingUp),
              "MAC-22: step \(step) paired=\(paired) is \(mode)")
    }
}
for attention in [false, true] {
    for preferred in [false, true] {
        let s = AppMode.settingUp.surfaces(menuBarPreferred: preferred, needsAttention: attention)
        check(!s.menuBarItem && !s.settingsAvailable && s.windowOnOpen == .setup
              && s.closingSetupWindowQuits && !s.opensAtLogin,
              "MAC-22: setting up shows only setup, whatever the menu bar preference (\(preferred)) or attention (\(attention))")
    }
}
let readyShown = AppMode.ready.surfaces(menuBarPreferred: true, needsAttention: false)
check(readyShown.menuBarItem && readyShown.settingsAvailable && readyShown.windowOnOpen == .settings
      && !readyShown.closingSetupWindowQuits && readyShown.opensAtLogin,
      "MAC-22: ready shows the menu bar item, offers Settings, opens Settings, keeps running and opens at login")
check(!AppMode.ready.surfaces(menuBarPreferred: false, needsAttention: false).menuBarItem,
      "MAC-22: ready with the item hidden in Settings keeps it hidden")
check(AppMode.ready.surfaces(menuBarPreferred: false, needsAttention: true).menuBarItem,
      "MAC-22, MAC-7: a hidden item comes back while something needs attention")

// MAC-22: the transitions in and out of ready.
var flow = SetupStepMachine(step: .tryIt, pairCompleted: true)
check(AppMode(setupStep: flow.step, isPaired: true) == .settingUp, "MAC-22: Try it is still setting up")
_ = flow.handle(.unlockedByWatch)
check(AppMode(setupStep: flow.step, isPaired: true) == .ready, "MAC-22: Try it succeeding makes the app ready")
var skipped = SetupStepMachine(step: .tryIt, pairCompleted: true)
_ = skipped.handle(.skipTryIt)
check(AppMode(setupStep: skipped.step, isPaired: true) == .ready, "MAC-22: skipping Try it makes the app ready")
var removed = SetupStepMachine(step: .done, pairCompleted: true)
_ = removed.handle(.startOverToPair)
check(removed.step == .pair && AppMode(setupStep: removed.step, isPaired: false) == .settingUp,
      "MAC-22: Remove Watch goes back to setting up, at Pair")
var wasReset = SetupStepMachine(step: .done, pairCompleted: true)
_ = wasReset.handle(.appReset)
check(wasReset.step == .welcome && !wasReset.pairCompleted
      && AppMode(setupStep: wasReset.step, isPaired: false) == .settingUp,
      "MAC-22: Reset goes back to setting up, at Welcome")
var broken = SetupStepMachine(step: .done, pairCompleted: true)
_ = broken.handle(.reconcile(.init(isPaired: true, certificatesSaved: true, scAuthLinked: false,
                                    axTrusted: false, unlockedSinceTryItBegan: false)))
check(AppMode(setupStep: broken.step, isPaired: true) == .ready,
      "MAC-22, MAC-7: something breaking while ready stays ready (the menu bar shows the fix)")
// MAC-22: SwiftUI reports the item leaving the menu bar when the mode hides it
// too (2026-12-02: entering setup turned Show in menu bar off for good).
check(AppMode.menuBarPreference(after: false, mode: .settingUp, current: true, needsAttention: false) == true,
      "MAC-22: setup hiding the item keeps Show in menu bar on")
check(AppMode.menuBarPreference(after: false, mode: .ready, current: true, needsAttention: false) == false,
      "MAC-22: the person removing the item while ready turns Show in menu bar off")
check(AppMode.menuBarPreference(after: false, mode: .ready, current: true, needsAttention: true) == true,
      "MAC-22: an item shown only for attention going away keeps the setting")
check(AppMode.menuBarPreference(after: true, mode: .ready, current: false, needsAttention: true) == false,
      "MAC-22: the item appearing for attention doesn't turn the setting on")
check(AppMode.menuBarPreference(after: true, mode: .ready, current: false, needsAttention: false) == true,
      "MAC-22: the item put back while ready turns the setting on")
check(MaintenanceMachine.Job.resetApp.description == "Reset", "MAC-6: the job is called Reset, not Uninstall")

if failures > 0 {
    print("mac-app-state-check: FAIL (\(failures) failures)")
    exit(1)
}
print("mac-app-state-check: PASS (\(passCount) checks)")
