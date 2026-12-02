import Foundation

// K2 unit check for the lock watcher's state machine. The script builds this
// with LockMachine.swift alone under $TMPDIR: no AppKit, no BLE, no launchd, no
// lock screen. Every non-ignored cell of docs/specs/unlock.md's table has a
// test here, named after its cell and UNLOCK id.

private enum Check: Error, CustomStringConvertible {
    case fail(String)
    var description: String {
        switch self { case .fail(let s): return s }
    }
}

private func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw Check.fail(message) }
}

private var checks = 0
private var failures = 0

private func check(_ label: String, _ body: () throws -> Void) {
    checks += 1
    do {
        try body()
        print("PASS \(label)") // log-ok: fixed test label, no person's data
    } catch {
        failures += 1
        print("FAIL \(label): \(error)") // log-ok: fixed test label and assertion detail
    }
}

private typealias M = LockMachine
private let a: M.AttemptID = 7          // the current attempt in the fixtures
private let stale: M.AttemptID = 999    // an id that is no longer current

private func fixture(_ state: M.State, enabled: Bool = true) -> M {
    M(state: state, enabled: enabled, nextAttemptID: 100)
}

private func transition(_ label: String, from: M.State, enabled: Bool = true,
                        event: M.Event, to: M.State, actions: [M.Action]) {
    check(label) {
        var m = fixture(from, enabled: enabled)
        let got = m.handle(event)
        try require(m.state == to, "state \(m.state) != \(to)")
        try require(got == actions, "actions \(got) != \(actions)")
        try require(m.enabled == enabled, "enabled changed unexpectedly")
    }
}

// MARK: - Cell-by-cell transitions

transition("Unlocked × lock → Locked + cancelPendingDrop (UNLOCK-1)",
           from: .unlocked, event: .lock, to: .locked, actions: [.cancelPendingDrop])

transition("Locked × input → Approving + connect, ask, 5 s timer (UNLOCK-1)",
           from: .locked, event: .input(linkUp: false), to: .approving(100),
           actions: [.connect, .askApproval(100), .startApprovalTimer(100, seconds: 5)])

transition("Locked × input while off → nothing (UNLOCK-22)",
           from: .locked, enabled: false, event: .input(linkUp: false),
           to: .locked, actions: [])

transition("Locked × displayWake → Linked + connect (UNLOCK-13)",
           from: .locked, event: .displayWake, to: .linked, actions: [.connect])

transition("Locked × displayWake while off → nothing (UNLOCK-22)",
           from: .locked, enabled: false, event: .displayWake, to: .locked, actions: [])

transition("Locked × unlock → Unlocked + removeCard (UNLOCK-14, -26)",
           from: .locked, event: .unlock, to: .unlocked, actions: [.removeCard(.unlocked)])

transition("Linked × input → Approving + ask, 3 s timer, no connect (UNLOCK-1)",
           from: .linked, event: .input(linkUp: true), to: .approving(100),
           actions: [.askApproval(100), .startApprovalTimer(100, seconds: 3)])

transition("Linked × input while off → nothing (UNLOCK-22)",
           from: .linked, enabled: false, event: .input(linkUp: true),
           to: .linked, actions: [])

transition("Linked × unlock → Unlocked + removeCard, dropAfter3s (UNLOCK-14, -26)",
           from: .linked, event: .unlock, to: .unlocked, actions: [.removeCard(.unlocked), .dropAfter3s])

transition("Linked × idle30s → Locked + drop (UNLOCK-14)",
           from: .linked, event: .idle30s, to: .locked, actions: [.drop])

transition("Linked × switchOff → Locked + drop (UNLOCK-22)",
           from: .linked, enabled: false, event: .switchOff, to: .locked, actions: [.drop])

transition("Approving × approved(same) → Settling + waitForSettle (UNLOCK-21)",
           from: .approving(a), event: .approved(a), to: .settling(a),
           actions: [.waitForSettle(a)])

transition("Approving × refused(same) → Cooldown + removeCard, startCooldown (UNLOCK-3, -26)",
           from: .approving(a), event: .refused(a), to: .cooldown,
           actions: [.removeCard(.attemptEnded), .startCooldown])

transition("Approving × unlock → Unlocked + removeCard, dropAfter3s, no type (UNLOCK-16, -26)",
           from: .approving(a), event: .unlock, to: .unlocked, actions: [.removeCard(.unlocked), .dropAfter3s])

transition("Approving × switchOff → Cooldown + removeCard, startCooldown (UNLOCK-22, -26)",
           from: .approving(a), enabled: false, event: .switchOff,
           to: .cooldown, actions: [.removeCard(.attemptEnded), .startCooldown])

transition("Settling × settleDone(same) on → Typed + insertCard, type, 7 s timer (UNLOCK-4, -26)",
           from: .settling(a), event: .settleDone(a), to: .typed(a),
           actions: [.insertCard(a), .type(a), .startTypedTimer(a, seconds: 7)])

transition("Settling × settleDone(same) off → Cooldown + removeCard, no card, no type (UNLOCK-22, -26)",
           from: .settling(a), enabled: false, event: .settleDone(a),
           to: .cooldown, actions: [.removeCard(.attemptEnded), .startCooldown])

transition("Settling × unlock → Unlocked + removeCard, dropAfter3s, no type (UNLOCK-16, -26)",
           from: .settling(a), event: .unlock, to: .unlocked, actions: [.removeCard(.unlocked), .dropAfter3s])

transition("Settling × switchOff → Cooldown + removeCard, startCooldown, no type (UNLOCK-22, -26)",
           from: .settling(a), enabled: false, event: .switchOff,
           to: .cooldown, actions: [.removeCard(.attemptEnded), .startCooldown])

transition("Typed × unlock with no watch SIGN (Touch ID, password) → Unlocked + removeCard, no toast (UNLOCK-26, -28)",
           from: .typed(a), event: .unlock, to: .unlocked, actions: [.removeCard(.unlocked), .dropAfter3s])

transition("Typed × watchSigned → Signed, no actions (UNLOCK-28)",
           from: .typed(a), event: .watchSigned, to: .signed(a), actions: [])

transition("Signed × unlock → Unlocked + removeCard, toast, dropAfter3s (UNLOCK-7, -26, -28)",
           from: .signed(a), event: .unlock, to: .unlocked,
           actions: [.removeCard(.unlocked), .unlockedByWatch(a), .dropAfter3s])

transition("Signed × typedTimeout(same) → Cooldown + removeCard, startCooldown (UNLOCK-3, -26)",
           from: .signed(a), event: .typedTimeout(a), to: .cooldown,
           actions: [.removeCard(.timedOut), .startCooldown])

check("Typed, then Touch ID mid-attempt with no SIGN → no toast; with a SIGN → toast (UNLOCK-28)") {
    var touchID = fixture(.typed(a))
    let none = touchID.handle(.unlock)
    try require(!none.contains(.unlockedByWatch(a)), "toast with no watch SIGN: \(none)")
    var watch = fixture(.typed(a))
    _ = watch.handle(.watchSigned)
    let got = watch.handle(.unlock)
    try require(got.contains(.unlockedByWatch(a)), "no toast after a watch SIGN: \(got)")
}

transition("Typed × typeSkipped(same) → Cooldown + removeCard, startCooldown, no toast (UNLOCK-8, -26)",
           from: .typed(a), event: .typeSkipped(a), to: .cooldown,
           actions: [.removeCard(.attemptEnded), .startCooldown])

check("Typed × typeSkipped then unlock (Touch ID) → no toast (UNLOCK-8)") {
    var m = fixture(.typed(a))
    _ = m.handle(.typeSkipped(a))
    let got = m.handle(.unlock)
    try require(m.state == .unlocked, "state \(m.state)")
    try require(!got.contains(.unlockedByWatch(a)), "toast after a skipped type: \(got)")
}

transition("Typed × typedTimeout(same) → Cooldown + removeCard, startCooldown (UNLOCK-3, -26)",
           from: .typed(a), event: .typedTimeout(a), to: .cooldown,
           actions: [.removeCard(.timedOut), .startCooldown])

transition("Cooldown × unlock → Unlocked + removeCard, dropAfter3s (UNLOCK-14, -26)",
           from: .cooldown, event: .unlock, to: .unlocked, actions: [.removeCard(.unlocked), .dropAfter3s])

transition("Cooldown × idle30s → Locked + drop (UNLOCK-14)",
           from: .cooldown, event: .idle30s, to: .locked, actions: [.drop])

transition("Cooldown × cooldownDone(linkUp) → Linked (UNLOCK-3)",
           from: .cooldown, event: .cooldownDone(linkUp: true), to: .linked, actions: [])

transition("Cooldown × cooldownDone(linkDown) → Locked (UNLOCK-3)",
           from: .cooldown, event: .cooldownDone(linkUp: false), to: .locked, actions: [])

// MARK: - Specific invariants

check("agentStarted in every state → removeCard, state and enabled unchanged (UNLOCK-26)") {
    let states: [M.State] = [.unlocked, .locked, .linked, .approving(a),
                              .settling(a), .typed(a), .signed(a), .cooldown]
    for state in states {
        for enabled in [true, false] {
            var m = fixture(state, enabled: enabled)
            let got = m.handle(.agentStarted)
            try require(m.state == state && m.enabled == enabled, "agentStarted in \(state) changed state")
            try require(got == [.removeCard(.agentStarted)], "agentStarted in \(state) → \(got)")
        }
    }
}

check("The typed timer is 7 s, past SIGN (3 s) + ECDH (3 s) through the watch (UNLOCK-26)") {
    try require(M.typedTimeoutSeconds == 7, "typedTimeoutSeconds \(M.typedTimeoutSeconds)")
}

check("Stale ids for approval, refusal, settle and timeout change nothing (UNLOCK-21)") {
    for (state, event) in [
        (M.State.approving(a), M.Event.approved(stale)),
        (.approving(a), .refused(stale)),
        (.settling(a), .settleDone(stale)),
        (.typed(a), .typedTimeout(stale)),
        (.typed(a), .typeSkipped(stale)),
        (.signed(a), .typedTimeout(stale)),
    ] {
        var m = fixture(state)
        let got = m.handle(event)
        try require(m.state == state, "stale \(event) changed state to \(m.state)")
        try require(got.isEmpty, "stale \(event) emitted \(got)")
    }
}

check("switchOff/switchOn set enabled and follow the table (UNLOCK-22)") {
    let states: [M.State] = [.unlocked, .locked, .linked, .approving(a),
                              .settling(a), .typed(a), .signed(a), .cooldown]
    for state in states {
        let expectedOffState: M.State
        let expectedOffActions: [M.Action]
        switch state {
        case .linked:
            expectedOffState = .locked
            expectedOffActions = [.drop]
        case .approving, .settling:
            expectedOffState = .cooldown
            expectedOffActions = [.removeCard(.attemptEnded), .startCooldown]
        default:
            expectedOffState = state
            expectedOffActions = []
        }
        var off = fixture(state, enabled: true)
        let offActions = off.handle(.switchOff)
        try require(!off.enabled, "switchOff in \(state) left enabled on")
        try require(off.state == expectedOffState, "switchOff in \(state) → \(off.state)")
        try require(offActions == expectedOffActions, "switchOff in \(state) → \(offActions)")

        var on = fixture(state, enabled: false)
        let onActions = on.handle(.switchOn)
        try require(on.state == state && on.enabled && onActions.isEmpty,
                    "switchOn in \(state) changed something")
    }
}

check("Every ignored cell keeps its state and emits nothing (UNLOCK-2, -16, -21)") {
    let ignored: [(M.State, M.Event)] = [
        (.unlocked, .input(linkUp: false)), (.unlocked, .input(linkUp: true)),
        (.unlocked, .displayWake), (.unlocked, .approved(a)), (.unlocked, .refused(a)),
        (.unlocked, .settleDone(a)), (.unlocked, .typedTimeout(a)), (.unlocked, .unlock),
        (.unlocked, .idle30s), (.unlocked, .cooldownDone(linkUp: true)),
        (.locked, .lock), (.locked, .approved(a)), (.locked, .refused(a)),
        (.locked, .settleDone(a)), (.locked, .typedTimeout(a)), (.locked, .idle30s),
        (.locked, .cooldownDone(linkUp: false)),
        (.linked, .lock), (.linked, .displayWake), (.linked, .approved(a)),
        (.linked, .refused(a)), (.linked, .settleDone(a)),
        (.linked, .cooldownDone(linkUp: true)),
        (.approving(a), .lock), (.approving(a), .input(linkUp: true)),
        (.approving(a), .displayWake), (.approving(a), .settleDone(a)),
        (.approving(a), .typedTimeout(a)), (.approving(a), .idle30s),
        (.approving(a), .cooldownDone(linkUp: false)),
        (.settling(a), .lock), (.settling(a), .input(linkUp: true)),
        (.settling(a), .displayWake), (.settling(a), .approved(a)),
        (.settling(a), .refused(a)), (.settling(a), .typedTimeout(a)),
        (.settling(a), .idle30s), (.settling(a), .cooldownDone(linkUp: true)),
        (.typed(a), .lock), (.typed(a), .input(linkUp: false)),
        (.typed(a), .displayWake), (.typed(a), .approved(a)), (.typed(a), .refused(a)),
        (.typed(a), .settleDone(a)), (.typed(a), .idle30s),
        (.typed(a), .cooldownDone(linkUp: false)),
        (.cooldown, .lock), (.cooldown, .input(linkUp: true)),
        (.cooldown, .displayWake), (.cooldown, .approved(a)), (.cooldown, .refused(a)),
        (.cooldown, .settleDone(a)), (.cooldown, .typedTimeout(a)),
        (.unlocked, .typeSkipped(a)), (.locked, .typeSkipped(a)), (.linked, .typeSkipped(a)),
        (.approving(a), .typeSkipped(a)), (.settling(a), .typeSkipped(a)),
        (.cooldown, .typeSkipped(a)),
        (.unlocked, .watchSigned), (.locked, .watchSigned), (.linked, .watchSigned),
        (.approving(a), .watchSigned), (.settling(a), .watchSigned), (.cooldown, .watchSigned),
        (.signed(a), .lock), (.signed(a), .input(linkUp: true)), (.signed(a), .displayWake),
        (.signed(a), .approved(a)), (.signed(a), .refused(a)), (.signed(a), .settleDone(a)),
        (.signed(a), .typeSkipped(a)), (.signed(a), .watchSigned), (.signed(a), .idle30s),
        (.signed(a), .cooldownDone(linkUp: true)),
    ]
    for (state, event) in ignored {
        var m = fixture(state)
        let got = m.handle(event)
        try require(m.state == state, "\(state) × \(event) changed state to \(m.state)")
        try require(got.isEmpty, "\(state) × \(event) emitted \(got)")
    }
}

check("Attempt ids are unique and never reused (UNLOCK-2)") {
    var m = fixture(.locked, enabled: true)
    var seen = Set<M.AttemptID>()
    for _ in 0..<50 {
        let got = m.handle(.input(linkUp: false))
        var id: M.AttemptID?
        for action in got {
            if case .askApproval(let x) = action { id = x }
        }
        try require(id != nil, "input did not start an attempt")
        try require(!seen.contains(id!), "attempt id reused")
        seen.insert(id!)
        _ = m.handle(.refused(id!))    // back to Cooldown
        _ = m.handle(.cooldownDone(linkUp: false))
    }
    try require(seen.count == 50, "not every attempt had its own id")
}

// MARK: - Seeded random walk over the safety invariants

private struct RNG {
    var s: UInt64
    mutating func next() -> UInt64 {
        s ^= s << 13
        s ^= s >> 7
        s ^= s << 17
        return s
    }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}

private func attemptID(of state: M.State) -> M.AttemptID? {
    switch state {
    case .approving(let x), .settling(let x), .typed(let x), .signed(let x): return x
    default: return nil
    }
}

private func randomEvent(_ rng: inout RNG, _ state: M.State) -> M.Event {
    // Attempt events carry the current id half the time; the rest are stale.
    func id() -> M.AttemptID {
        if let current = attemptID(of: state), rng.int(2) == 0 { return current }
        return UInt64(rng.int(20) + 1)
    }
    switch rng.int(15) {
    case 0: return .lock
    case 1: return .unlock
    case 2: return .input(linkUp: rng.int(2) == 0)
    case 3: return .displayWake
    case 4: return .approved(id())
    case 5: return .refused(id())
    case 6: return .settleDone(id())
    case 7: return .typedTimeout(id())
    case 8: return .idle30s
    case 9: return .cooldownDone(linkUp: rng.int(2) == 0)
    case 10: return .switchOff
    case 11: return .typeSkipped(id())
    case 12: return .watchSigned
    case 13: return .agentStarted
    default: return .switchOn
    }
}

check("20 000 seeded random events × 6 seeds preserve the safety invariants (UNLOCK-2, -8, -16, -21, -22, -26, -28)") {
    for seed: UInt64 in [1, 2, 3, 4, 5, 6] {
        var rng = RNG(s: seed)
        var m = M(enabled: seed % 2 == 0)
        var approvedIDs = Set<M.AttemptID>()
        var typedIDs = Set<M.AttemptID>()
        var askedIDs = Set<M.AttemptID>()
        var inFlight = Set<M.AttemptID>()
        var skippedIDs = Set<M.AttemptID>()
        var signedIDs = Set<M.AttemptID>()
        var cardIn: M.AttemptID?           // the card as the adapter would leave it

        for step in 0..<20_000 {
            let before = m.state
            let beforeEnabled = m.enabled
            let event = randomEvent(&rng, before)

            var copy = m
            let actions = m.handle(event)
            let copyActions = copy.handle(event)
            try require(actions == copyActions && copy.state == m.state && copy.enabled == m.enabled,
                        "seed \(seed) step \(step): handler is not pure")

            switch event {
            case .switchOff: try require(!m.enabled, "seed \(seed) step \(step): switchOff left enabled on")
            case .switchOn: try require(m.enabled, "seed \(seed) step \(step): switchOn left enabled off")
            default: try require(m.enabled == beforeEnabled, "seed \(seed) step \(step): enabled changed by \(event)")
            }

            for action in actions {
                switch action {
                case .askApproval(let x):
                    try require(beforeEnabled, "seed \(seed) step \(step): asked while off (UNLOCK-22)")
                    try require(before != .unlocked, "seed \(seed) step \(step): asked while unlocked (UNLOCK-16)")
                    try require(!askedIDs.contains(x), "seed \(seed) step \(step): id \(x) asked twice (UNLOCK-2)")
                    try require(inFlight.isEmpty, "seed \(seed) step \(step): second attempt in flight (UNLOCK-2)")
                    askedIDs.insert(x)
                case .type(let x):
                    try require(beforeEnabled, "seed \(seed) step \(step): typed while off (UNLOCK-22)")
                    try require(before != .unlocked && m.state != .unlocked,
                                "seed \(seed) step \(step): typed in Unlocked (UNLOCK-16)")
                    if case .settling(let current) = before {
                        try require(current == x, "seed \(seed) step \(step): type for a non-current attempt")
                    } else {
                        try require(false, "seed \(seed) step \(step): type outside Settling")
                    }
                    if case .settleDone = event { } else {
                        try require(false, "seed \(seed) step \(step): type not from settleDone")
                    }
                    try require(approvedIDs.contains(x), "seed \(seed) step \(step): type without approval")
                    try require(!typedIDs.contains(x), "seed \(seed) step \(step): type twice for id \(x)")
                    try require(inFlight == [x], "seed \(seed) step \(step): type while no/other attempt in flight")
                    typedIDs.insert(x)
                case .unlockedByWatch(let x):
                    try require(typedIDs.contains(x) && !skippedIDs.contains(x),
                                "seed \(seed) step \(step): toast for an attempt that typed nothing (UNLOCK-8)")
                    try require(signedIDs.contains(x),
                                "seed \(seed) step \(step): toast for an attempt the watch never signed for (UNLOCK-28)")
                    if case .signed(let current) = before {
                        try require(current == x, "seed \(seed) step \(step): toast for a non-current attempt")
                    } else {
                        try require(false, "seed \(seed) step \(step): toast outside Signed")
                    }
                    if case .unlock = event { } else {
                        try require(false, "seed \(seed) step \(step): toast not from unlock")
                    }
                case .insertCard(let x):
                    try require(beforeEnabled, "seed \(seed) step \(step): card inserted while off (UNLOCK-22)")
                    try require(approvedIDs.contains(x), "seed \(seed) step \(step): card inserted without approval (UNLOCK-26)")
                    try require(before == .settling(x) && event == .settleDone(x) && actions.contains(.type(x)),
                                "seed \(seed) step \(step): card inserted outside the type step (UNLOCK-26)")
                    try require(cardIn == nil, "seed \(seed) step \(step): card inserted twice")
                    cardIn = x
                case .removeCard:
                    cardIn = nil
                case .startCooldown:
                    try require(actions.contains { if case .removeCard = $0 { return true }; return false },
                                "seed \(seed) step \(step): attempt ended without removing the card (UNLOCK-26)")
                default:
                    break
                }
            }
            switch m.state {
            case .typed(let x), .signed(let x):
                try require(cardIn == nil || cardIn == x, "seed \(seed) step \(step): card in for another attempt")
            default:
                try require(cardIn == nil, "seed \(seed) step \(step): card left in after the attempt, in \(m.state) (UNLOCK-26)")
            }
            if case .unlock = event, before != .unlocked {
                try require(actions.contains(.removeCard(.unlocked)), "seed \(seed) step \(step): unlock kept the card (UNLOCK-26)")
            }

            if case .approved(let x) = event, case .approving(let current) = before, x == current {
                approvedIDs.insert(x)
            }
            if case .typeSkipped(let x) = event, case .typed(let current) = before, x == current {
                skippedIDs.insert(x)
            }
            if case .watchSigned = event, case .typed(let current) = before {
                signedIDs.insert(current)
            }
            if let current = attemptID(of: m.state) {
                inFlight = [current]
            } else {
                inFlight.removeAll()
            }
            try require(inFlight.count <= 1, "seed \(seed) step \(step): more than one attempt in flight")
        }
    }
}

if failures > 0 {
    print("lock-machine-check: FAIL (\(failures) of \(checks) checks failed)") // log-ok: fixed assertion counts
    exit(1)
}
print("lock-machine-check: PASS (\(checks) checks)") // log-ok: fixed assertion count
