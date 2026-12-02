import Foundation

/// The lock watcher as a pure `(state, event) -> (state, actions)` machine.
///
/// This is the table in docs/specs/unlock.md, cell for cell. It uses Foundation
/// only — no AppKit, IOKit, Bluetooth, clocks or timers — so it compiles and
/// runs alone in the K2 check. All I/O, timers and typing live in LockWatcher,
/// which sends events here and carries out the returned actions.
///
/// An attempt is identified by a `UInt64` handed out when `input` starts one.
/// Events for any other id are stale and change nothing (UNLOCK-21), so a late
/// approval or a fired timer from an abandoned attempt cannot type.
///
/// The smart card is transient (UNLOCK-26): absent by default, inserted only
/// when an approved attempt is about to type, and removed whenever an attempt
/// ends, the Mac unlocks, or the agent starts. Removal is idempotent, so it is
/// emitted on every such edge rather than tracked.
struct LockMachine {
    typealias AttemptID = UInt64

    enum State: Equatable {
        case unlocked
        case locked          // link down
        case linked          // locked, link up, idle
        case approving(AttemptID)
        case settling(AttemptID)
        case typed(AttemptID)
        /// Typed, and the watch has signed for the token since (UNLOCK-28).
        case signed(AttemptID)
        case cooldown
    }

    enum Event: Equatable {
        case lock
        case unlock
        case input(linkUp: Bool)
        case displayWake
        case approved(AttemptID)
        case refused(AttemptID)      // a refusal, an error or the approval timer
        case settleDone(AttemptID)
        case typedTimeout(AttemptID) // `typedTimeoutSeconds` in Typed/Signed with no unlock
        /// The adapter pressed no keys after `type` (typing turned off at the
        /// last moment, a dry run, or already unlocked): no toast (UNLOCK-8).
        case typeSkipped(AttemptID)
        /// The token's SIGN through the watch succeeded (AgentXPC). It carries
        /// no attempt id: the token doesn't know one. Only Typed takes it.
        case watchSigned
        case idle30s
        case cooldownDone(linkUp: Bool)
        case switchOff
        case switchOn
        /// The agent process started: a card left in by a crash goes (UNLOCK-26).
        case agentStarted
    }

    /// Why the card is removed; logged, and checked in K2.
    enum CardRemoval: String, Equatable {
        case unlocked, attemptEnded = "attempt-ended", timedOut = "timed-out", agentStarted = "agent-start"
    }

    /// The card stays in until SIGN (3 s) and ECDH (3 s) through the watch could
    /// both have finished: removed earlier, loginwindow loses the token mid-sign
    /// (2026-12-02: removed 4.4 s after "sign via watch", before the watch answered).
    static let typedTimeoutSeconds = 7

    enum Action: Equatable {
        case connect
        case askApproval(AttemptID)
        case startApprovalTimer(AttemptID, seconds: Int)
        case waitForSettle(AttemptID) // adapter waits until ≥0.9 s after the input
        /// Add our token (`WatchUnlock --card-on`), right before typing (UNLOCK-26).
        case insertCard(AttemptID)
        case type(AttemptID)
        case startTypedTimer(AttemptID, seconds: Int)
        /// Remove our token (`WatchUnlock --card-off`). Idempotent (UNLOCK-26).
        case removeCard(CardRemoval)
        case unlockedByWatch(AttemptID)
        case drop
        case dropAfter3s
        case cancelPendingDrop
        case startCooldown
    }

    private(set) var state: State
    /// Unlock with Watch is on, and the agent was not started with --no-typing.
    private(set) var enabled: Bool
    private var nextAttemptID: AttemptID

    init(state: State = .unlocked, enabled: Bool = true, nextAttemptID: AttemptID = 1) {
        self.state = state
        self.enabled = enabled
        self.nextAttemptID = nextAttemptID
    }

    private mutating func newAttempt() -> AttemptID {
        let id = nextAttemptID
        nextAttemptID += 1
        return id
    }

    /// Exhaustive over (state, event). Every event is named in every state:
    /// adding a state or an event fails to compile until its cell is written.
    mutating func handle(_ event: Event) -> [Action] {
        switch (state, event) {
        // MARK: Unlocked
        case (.unlocked, .lock):
            state = .locked
            return [.cancelPendingDrop]
        case (.unlocked, .switchOff):
            enabled = false
            return []
        case (.unlocked, .switchOn):
            enabled = true
            return []
        case (.unlocked, .unlock), (.unlocked, .input), (.unlocked, .displayWake),
             (.unlocked, .approved), (.unlocked, .refused), (.unlocked, .settleDone),
             (.unlocked, .typedTimeout), (.unlocked, .typeSkipped), (.unlocked, .watchSigned),
             (.unlocked, .idle30s), (.unlocked, .cooldownDone):
            return []

        case (.unlocked, .agentStarted):                      // UNLOCK-26
            return [.removeCard(.agentStarted)]

        // MARK: Locked (link down)
        case (.locked, .input):
            guard enabled else { return [] }               // UNLOCK-22
            let id = newAttempt()
            state = .approving(id)
            return [.connect, .askApproval(id), .startApprovalTimer(id, seconds: 5)]
        case (.locked, .displayWake):
            guard enabled else { return [] }               // UNLOCK-22
            state = .linked
            return [.connect]
        case (.locked, .unlock):
            state = .unlocked
            return [.removeCard(.unlocked)]
        case (.locked, .switchOff):
            enabled = false
            return []
        case (.locked, .switchOn):
            enabled = true
            return []
        case (.locked, .lock), (.locked, .approved), (.locked, .refused),
             (.locked, .settleDone), (.locked, .typedTimeout), (.locked, .typeSkipped),
             (.locked, .watchSigned), (.locked, .idle30s), (.locked, .cooldownDone):
            return []

        case (.locked, .agentStarted):                      // UNLOCK-26
            return [.removeCard(.agentStarted)]

        // MARK: Linked (locked, link up, idle)
        case (.linked, .input):
            guard enabled else { return [] }               // UNLOCK-22
            let id = newAttempt()
            state = .approving(id)
            return [.askApproval(id), .startApprovalTimer(id, seconds: 3)]
        case (.linked, .unlock):
            state = .unlocked
            return [.removeCard(.unlocked), .dropAfter3s]
        case (.linked, .idle30s):
            state = .locked
            return [.drop]
        case (.linked, .switchOff):
            enabled = false
            state = .locked
            return [.drop]
        case (.linked, .switchOn):
            enabled = true
            return []
        case (.linked, .lock), (.linked, .displayWake), (.linked, .approved),
             (.linked, .refused), (.linked, .settleDone), (.linked, .typedTimeout),
             (.linked, .typeSkipped), (.linked, .watchSigned), (.linked, .cooldownDone):
            return []

        case (.linked, .agentStarted):                      // UNLOCK-26
            return [.removeCard(.agentStarted)]

        // MARK: Approving
        case (.approving(let a), .approved(let id)) where id == a:
            state = .settling(a)
            return [.waitForSettle(a)]
        case (.approving, .approved):                       // UNLOCK-21: stale id
            return []
        case (.approving(let a), .refused(let id)) where id == a:
            state = .cooldown
            return [.removeCard(.attemptEnded), .startCooldown]
        case (.approving, .refused):                        // UNLOCK-21: stale id
            return []
        case (.approving, .unlock):
            state = .unlocked
            return [.removeCard(.unlocked), .dropAfter3s]
        case (.approving, .switchOff):
            enabled = false
            state = .cooldown
            return [.removeCard(.attemptEnded), .startCooldown]
        case (.approving, .switchOn):
            enabled = true
            return []
        case (.approving, .lock), (.approving, .input), (.approving, .displayWake),
             (.approving, .settleDone), (.approving, .typedTimeout), (.approving, .typeSkipped),
             (.approving, .watchSigned), (.approving, .idle30s), (.approving, .cooldownDone):
            return []

        case (.approving, .agentStarted):                      // UNLOCK-26
            return [.removeCard(.agentStarted)]

        // MARK: Settling (approved, waiting out the 0.9 s)
        case (.settling(let a), .settleDone(let id)) where id == a:
            guard enabled else {                            // UNLOCK-22: no type while off
                state = .cooldown
                return [.removeCard(.attemptEnded), .startCooldown]
            }
            state = .typed(a)
            return [.insertCard(a), .type(a), .startTypedTimer(a, seconds: Self.typedTimeoutSeconds)]
        case (.settling, .settleDone):                      // UNLOCK-21: stale id
            return []
        case (.settling, .unlock):
            state = .unlocked
            return [.removeCard(.unlocked), .dropAfter3s]   // never types
        case (.settling, .switchOff):
            enabled = false
            state = .cooldown
            return [.removeCard(.attemptEnded), .startCooldown] // never types
        case (.settling, .switchOn):
            enabled = true
            return []
        case (.settling, .lock), (.settling, .input), (.settling, .displayWake),
             (.settling, .approved), (.settling, .refused), (.settling, .typedTimeout),
             (.settling, .typeSkipped), (.settling, .watchSigned), (.settling, .idle30s),
             (.settling, .cooldownDone):
            return []

        case (.settling, .agentStarted):                      // UNLOCK-26
            return [.removeCard(.agentStarted)]

        // MARK: Typed (waiting for the unlock, `typedTimeoutSeconds`)
        case (.typed(let a), .typedTimeout(let id)) where id == a:
            state = .cooldown
            return [.removeCard(.timedOut), .startCooldown]
        case (.typed, .typedTimeout):                       // UNLOCK-21: stale id
            return []
        case (.typed(let a), .typeSkipped(let id)) where id == a:
            state = .cooldown                               // nothing typed: no toast (UNLOCK-8)
            return [.removeCard(.attemptEnded), .startCooldown]
        case (.typed, .typeSkipped):                        // UNLOCK-21: stale id
            return []
        case (.typed(let a), .watchSigned):
            state = .signed(a)
            return []
        case (.typed, .unlock):                             // Touch ID or the password: no toast (UNLOCK-28)
            state = .unlocked
            return [.removeCard(.unlocked), .dropAfter3s]
        case (.typed, .switchOff):
            enabled = false
            return []
        case (.typed, .switchOn):
            enabled = true
            return []
        case (.typed, .lock), (.typed, .input), (.typed, .displayWake),
             (.typed, .approved), (.typed, .refused), (.typed, .settleDone),
             (.typed, .idle30s), (.typed, .cooldownDone):
            return []

        case (.typed, .agentStarted):                      // UNLOCK-26
            return [.removeCard(.agentStarted)]

        // MARK: Signed (typed, and the watch signed for the token)
        case (.signed(let a), .unlock):
            state = .unlocked
            return [.removeCard(.unlocked), .unlockedByWatch(a), .dropAfter3s]
        case (.signed(let a), .typedTimeout(let id)) where id == a:
            state = .cooldown
            return [.removeCard(.timedOut), .startCooldown]
        case (.signed, .typedTimeout):                      // UNLOCK-21: stale id
            return []
        case (.signed, .switchOff):
            enabled = false
            return []
        case (.signed, .switchOn):
            enabled = true
            return []
        case (.signed, .lock), (.signed, .input), (.signed, .displayWake),
             (.signed, .approved), (.signed, .refused), (.signed, .settleDone),
             (.signed, .typeSkipped), (.signed, .watchSigned), (.signed, .idle30s),
             (.signed, .cooldownDone):
            return []

        case (.signed, .agentStarted):                      // UNLOCK-26
            return [.removeCard(.agentStarted)]

        // MARK: Cooldown (2 s after a failed attempt)
        case (.cooldown, .unlock):
            state = .unlocked
            return [.removeCard(.unlocked), .dropAfter3s]
        case (.cooldown, .idle30s):
            state = .locked
            return [.drop]
        case (.cooldown, .cooldownDone(let linkUp)):
            state = linkUp ? .linked : .locked
            return []
        case (.cooldown, .switchOff):
            enabled = false
            return []
        case (.cooldown, .switchOn):
            enabled = true
            return []
        case (.cooldown, .lock), (.cooldown, .input), (.cooldown, .displayWake),
             (.cooldown, .approved), (.cooldown, .refused), (.cooldown, .settleDone),
             (.cooldown, .typedTimeout), (.cooldown, .typeSkipped), (.cooldown, .watchSigned):
            return []
        case (.cooldown, .agentStarted):                    // UNLOCK-26
            return [.removeCard(.agentStarted)]
        }
    }
}
