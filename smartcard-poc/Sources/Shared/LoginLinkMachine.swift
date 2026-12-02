import Foundation

/// Pure state machine for Setup Step 4 ("Link to your login", PAIR-9..11).
/// Replaces ad-hoc `loginLinkBusy`, `loginLinkStage`, and `loginLinkError` flags.
struct LoginLinkMachine: Equatable {
    enum Failure: Equatable {
        case watchOffWrist
        case watchLocked
        case watchPaused
        case watchTooFar
        case watchUnpaired
        case watchUnreachable
        case watchRefused(String)
        case agentUnavailable
        case adminCancelled
        case adminFailed(String)

        var userMessage: String {
            switch self {
            case .watchOffWrist:
                return "Put your watch on your wrist, then try again."
            case .watchLocked:
                return "Unlock your watch first, then try again."
            case .watchPaused:
                return "Unpause WatchUnlock on your watch, then try again."
            case .watchTooFar:
                return "Hold your watch closer to your Mac, then try again."
            case .watchUnpaired:
                return "This watch is no longer paired with your Mac. Click Remove Watch… to pair again."
            case .watchUnreachable:
                return "Could not reach your watch. Make sure WatchUnlock is running on it, then try again."
            case .watchRefused(let code):
                return "Watch refused (\(code)). Make sure it's on your wrist and unlocked."
            case .agentUnavailable:
                return "Background helper could not start. Check Login Items in System Settings."
            case .adminCancelled:
                return "WatchUnlock can't unlock your Mac without this step."
            case .adminFailed(let message):
                return message
            }
        }

        static func fromWatchReason(_ reason: String) -> Failure {
            if reason.contains("off-body") { return .watchOffWrist }
            if reason.contains("keyguard-locked") { return .watchLocked }
            if reason.contains("paused") { return .watchPaused }
            if reason.contains("rssi") { return .watchTooFar }
            if reason.contains("unpaired") || reason.contains("not-paired") || reason.contains("unauth") {
                return .watchUnpaired
            }
            if reason.contains("transport") { return .watchUnreachable }
            return .watchRefused(reason)
        }
    }

    enum State: Equatable {
        case idle
        /// The agent is looking for the watch; nothing is on the watch yet (PAIR-15).
        case reachingWatch
        /// The agent reached the watch and asked it to approve.
        case approvingOnWatch
        case waitingForAdminPassword(hashHex: String)
        case linked
        case failed(Failure)
    }

    enum Event: Equatable {
        case start
        /// The agent connected to the watch and sent the approval request (PAIR-15).
        case watchReached
        case cardPrepared(hashHex: String)
        case cardPrepFailed(Failure)
        case adminSucceeded
        case adminCancelled
        case adminFailed(String)
        case reset
    }

    enum Action: Equatable {
        case pauseSetupSampler
        case prepareCardViaAgent
        /// Unregister the card, so the admin prompt takes the password (MAC-16)
        /// and the card stays out between attempts (UNLOCK-26).
        case removeCard
        case promptAdminScAuthPair(hashHex: String)
        case dropAgentSetupLink
        case rollbackCardRegistration
        case advanceSetupStep
    }

    private(set) var state: State = .idle

    init(state: State = .idle) {
        self.state = state
    }

    var isBusy: Bool {
        switch state {
        case .reachingWatch, .approvingOnWatch, .waitingForAdminPassword: return true
        case .idle, .linked, .failed: return false
        }
    }

    var errorMessage: String? {
        if case .failed(let f) = state { return f.userMessage }
        return nil
    }

    var progressMessage: String? {
        switch state {
        case .reachingWatch:
            return "Looking for your watch… Keep WatchUnlock open on it, near your Mac."
        case .approvingOnWatch:
            return "Approve on your watch."
        case .waitingForAdminPassword:
            return "Approved on watch. Enter your Mac password in the macOS prompt…"
        case .idle, .linked, .failed:
            return nil
        }
    }

    var primaryButtonTitle: String {
        if case .failed = state { return "Try Again" }
        return "Link to Login"
    }

    mutating func handle(_ event: Event) -> [Action] {
        switch (state, event) {
        case (_, .reset):
            state = .idle
            return []

        case (.idle, .start), (.failed, .start):
            state = .reachingWatch
            return [.pauseSetupSampler, .prepareCardViaAgent]

        case (.reachingWatch, .start), (.approvingOnWatch, .start), (.waitingForAdminPassword, .start), (.linked, .start):
            return []

        case (.reachingWatch, .watchReached):
            state = .approvingOnWatch
            return []

        case (_, .watchReached):
            return []

        case (.reachingWatch, .cardPrepared(let hashHex)), (.approvingOnWatch, .cardPrepared(let hashHex)):
            state = .waitingForAdminPassword(hashHex: hashHex)
            return [.removeCard, .promptAdminScAuthPair(hashHex: hashHex)]

        case (.reachingWatch, .cardPrepFailed(let failure)), (.approvingOnWatch, .cardPrepFailed(let failure)):
            state = .failed(failure)
            return [.dropAgentSetupLink]

        case (.waitingForAdminPassword, .adminSucceeded):
            state = .linked
            return [.dropAgentSetupLink, .removeCard, .advanceSetupStep]

        case (.waitingForAdminPassword, .adminCancelled):
            // PAIR-10: never leave an unlinked card registered.
            state = .failed(.adminCancelled)
            return [.dropAgentSetupLink, .rollbackCardRegistration]

        case (.waitingForAdminPassword, .adminFailed(let msg)):
            state = .failed(.adminFailed(msg))
            return [.dropAgentSetupLink, .rollbackCardRegistration]

        case (.idle, _), (.linked, _), (.failed, _),
             (.reachingWatch, .adminSucceeded), (.reachingWatch, .adminCancelled), (.reachingWatch, .adminFailed),
             (.approvingOnWatch, .adminSucceeded), (.approvingOnWatch, .adminCancelled), (.approvingOnWatch, .adminFailed),
             (.waitingForAdminPassword, .cardPrepared), (.waitingForAdminPassword, .cardPrepFailed):
            return []
        }
    }
}
