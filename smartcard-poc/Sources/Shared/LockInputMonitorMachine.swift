import Foundation

/// Pure state machine translating 10 Hz HID-idle + display-sleep observations
/// into discrete `LockMachine` triggers (UNLOCK-1, UNLOCK-13, UNLOCK-14).
///
/// Replaces the implicit `locked`, `lastIdle`, `displayWasAsleep`, and
/// `lastActivity` variables in `LockWatcher`, and eliminates the 1.5 s post-lock
/// dead zone that swallowed rapid key presses after `⌃⌘Q` on "Try it".
struct LockInputMonitorMachine: Equatable {
    /// Grace window right after `screenIsLocked` so the key-up of `⌃⌘Q` itself
    /// never triggers an immediate auto-unlock as the screen locks.
    static let postLockKeyReleaseGrace: TimeInterval = 0.35
    /// Minimum quiet gap between consecutive HID triggers so holding a key down
    /// (key repeat every ~30 ms) only emits one `.userInput` trigger.
    static let rearmIdleThreshold: TimeInterval = 0.30
    /// Maximum `hidIdle` treated as fresh human activity on a 10 Hz poll.
    static let activeInputCeiling: TimeInterval = 0.25
    /// Idle timeout while locked before dropping the pre-warmed BLE link (UNLOCK-14).
    static let lockIdleTimeout: TimeInterval = 30.0

    enum State: Equatable {
        case unlocked
        case locked(
            lockedAt: TimeInterval,
            lastActivityAt: TimeInterval,
            lastHidIdle: TimeInterval,
            displayAsleep: Bool,
            inputArmed: Bool,
        )
    }

    enum Event: Equatable {
        case screenLocked(now: TimeInterval, hidIdle: TimeInterval, displayAsleep: Bool)
        case screenUnlocked
        case poll(now: TimeInterval, hidIdle: TimeInterval, displayAsleep: Bool)
    }

    enum Trigger: Equatable {
        case displayWoke
        case userInput
        case idleTimeout30s
    }

    private(set) var state: State = .unlocked

    init(state: State = .unlocked) {
        self.state = state
    }

    var isLocked: Bool {
        if case .locked = state { return true }
        return false
    }

    mutating func handle(_ event: Event) -> [Trigger] {
        switch (state, event) {
        case (_, .screenUnlocked):
            state = .unlocked
            return []

        case (_, .screenLocked(let now, let hidIdle, let displayAsleep)):
            state = .locked(
                lockedAt: now,
                lastActivityAt: now,
                lastHidIdle: hidIdle,
                displayAsleep: displayAsleep,
                inputArmed: hidIdle >= Self.rearmIdleThreshold,
            )
            return []

        case (.unlocked, .poll):
            return []

        case (.locked(let lockedAt, var lastActivityAt, let prevIdle, let wasAsleep, var armed),
              .poll(let now, let hidIdle, let displayAsleep)):
            var triggers: [Trigger] = []

            if wasAsleep && !displayAsleep {
                lastActivityAt = now
                triggers.append(.displayWoke)
            }

            if now - lastActivityAt > Self.lockIdleTimeout {
                lastActivityAt = now
                triggers.append(.idleTimeout30s)
            }

            let pastLockGrace = (now - lockedAt) >= Self.postLockKeyReleaseGrace
            if hidIdle >= Self.rearmIdleThreshold {
                armed = true
            }

            // Detect either a fresh press from an armed quiet state (`hidIdle < 0.25` after `>= 0.30` idle)
            // or a sharp drop in `hidIdle` (`hidIdle + 0.20 < prevIdle`) once past the 0.35 s `⌃⌘Q` grace.
            let freshPressFromQuiet = armed && hidIdle < Self.activeInputCeiling && prevIdle >= Self.rearmIdleThreshold
            let sharpIdleDrop = pastLockGrace && hidIdle < Self.activeInputCeiling && (hidIdle + 0.20 < prevIdle)
            if pastLockGrace && (freshPressFromQuiet || sharpIdleDrop) {
                lastActivityAt = now
                armed = false
                triggers.append(.userInput)
            }

            state = .locked(
                lockedAt: lockedAt,
                lastActivityAt: lastActivityAt,
                lastHidIdle: hidIdle,
                displayAsleep: displayAsleep,
                inputArmed: armed,
            )
            return triggers
        }
    }
}
