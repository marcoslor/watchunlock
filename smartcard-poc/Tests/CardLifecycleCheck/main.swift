import Foundation

// K2 check for the transient card (UNLOCK-26), built with LockMachine.swift
// alone under $TMPDIR. Every (state, event) pair, with the attempt's own id and
// a stale one, switch on and off, is checked against the card table in
// docs/specs/unlock.md: the card goes in only to type for an approved attempt,
// and goes out on unlock, on every attempt end, on the typed timeout and on
// agent start.

private typealias M = LockMachine
private let a: M.AttemptID = 7
private let stale: M.AttemptID = 999

private var checks = 0
private var failures = 0

private func check(_ condition: Bool, _ label: String) {
    checks += 1
    if condition {
        print("PASS \(label)") // log-ok: fixed test label
    } else {
        failures += 1
        print("FAIL \(label)") // log-ok: fixed test label
    }
}

private let states: [M.State] = [.unlocked, .locked, .linked, .approving(a), .settling(a),
                                 .typed(a), .signed(a), .cooldown]

private func events(_ id: M.AttemptID) -> [M.Event] {
    [.lock, .unlock, .input(linkUp: false), .input(linkUp: true), .displayWake,
     .approved(id), .refused(id), .settleDone(id), .typedTimeout(id), .typeSkipped(id),
     .watchSigned, .idle30s, .cooldownDone(linkUp: false), .cooldownDone(linkUp: true),
     .switchOff, .switchOn, .agentStarted]
}

private func cardActions(_ actions: [M.Action]) -> [M.Action] {
    actions.filter {
        switch $0 {
        case .insertCard, .removeCard: return true
        default: return false
        }
    }
}

/// The card column of the spec table, written out independently of the machine.
private func expected(_ state: M.State, _ event: M.Event, enabled: Bool) -> [M.Action] {
    switch (state, event) {
    case (_, .agentStarted):
        return [.removeCard(.agentStarted)]
    case (.unlocked, .unlock):
        return []
    case (_, .unlock):
        return [.removeCard(.unlocked)]
    case (.settling(let x), .settleDone(let y)) where x == y:
        return enabled ? [.insertCard(x)] : [.removeCard(.attemptEnded)]
    case (.approving(let x), .refused(let y)) where x == y:
        return [.removeCard(.attemptEnded)]
    case (.approving, .switchOff), (.settling, .switchOff):
        return [.removeCard(.attemptEnded)]
    case (.typed(let x), .typeSkipped(let y)) where x == y:
        return [.removeCard(.attemptEnded)]
    case (.typed(let x), .typedTimeout(let y)) where x == y,
         (.signed(let x), .typedTimeout(let y)) where x == y:
        return [.removeCard(.timedOut)]
    default:
        return []
    }
}

for state in states {
    for enabled in [true, false] {
        for id in [a, stale] {
            for event in events(id) {
                var m = M(state: state, enabled: enabled, nextAttemptID: 100)
                let got = cardActions(m.handle(event))
                let want = expected(state, event, enabled: enabled)
                check(got == want,
                      "UNLOCK-26: \(state) × \(event) (\(enabled ? "on" : "off")) → card \(want), got \(got)")
            }
        }
    }
}

// One whole approved attempt: in for the type step, out on the unlock.
do {
    var m = M(state: .locked, enabled: true, nextAttemptID: 1)
    var log: [M.Action] = []
    log += cardActions(m.handle(.input(linkUp: true)))
    log += cardActions(m.handle(.approved(1)))
    log += cardActions(m.handle(.settleDone(1)))
    log += cardActions(m.handle(.watchSigned))
    log += cardActions(m.handle(.unlock))
    check(log == [.insertCard(1), .removeCard(.unlocked)],
          "UNLOCK-26: an approved attempt inserts the card once, at the type step, and removes it on unlock")
}

// A refused attempt never inserts the card.
do {
    var m = M(state: .locked, enabled: true, nextAttemptID: 1)
    var log: [M.Action] = []
    log += cardActions(m.handle(.input(linkUp: false)))
    log += cardActions(m.handle(.refused(1)))
    check(!log.contains(.insertCard(1)), "UNLOCK-5, -26: a refused attempt never inserts the card")
}

if failures > 0 {
    print("card-lifecycle-check: FAIL (\(failures) of \(checks) checks failed)") // log-ok: fixed assertion counts
    exit(1)
}
print("card-lifecycle-check: PASS (\(checks) checks)") // log-ok: fixed assertion count
