import Foundation

/// Pure state machine for Settings → Troubleshooting: Repair, Remove Watch and
/// Reset (MAC-6, MAC-7, MAC-16, MAC-17). Reset was called Uninstall; the app
/// stays installed and setup starts over, so it is a reset (MAC-22).
///
/// Every job takes the card out first, so the one admin prompt it may open takes
/// the account password (a registered card makes macOS ask for its PIN; MAC-16).
/// Remove Watch and Reset run their admin step before they delete anything
/// local, and delete only once it succeeded. A cancelled or failed prompt changes
/// nothing local (MAC-17).
struct MaintenanceMachine: Equatable {
    enum Job: Equatable, CustomStringConvertible {
        case repair
        case removeWatch
        case resetApp

        var description: String {
            switch self {
            case .repair: return "Repair"
            case .removeWatch: return "Remove Watch"
            case .resetApp: return "Reset"
            }
        }
    }

    /// What the Mac looks like when a job starts.
    struct Reality: Equatable {
        /// Key-1's SHA-1 public-key hash: the saved one, or one derived from the
        /// saved certificate. Nil when neither exists.
        var loginKeyHash: String?
        /// `sc_auth list` shows that hash for this user.
        var scAuthPaired: Bool
        /// The watch's login and wrap certificates are on disk, so the agent can
        /// add the card for an attempt (UNLOCK-26).
        var certificatesSaved: Bool
    }

    enum Outcome: Equatable {
        case repaired
        case repairNeedsNewPairing
        case watchRemoved
        case appReset
        case cancelled(Job)
        case failed(Job, String)

        var job: Job {
            switch self {
            case .repaired, .repairNeedsNewPairing: return .repair
            case .watchRemoved: return .removeWatch
            case .appReset: return .resetApp
            case .cancelled(let job), .failed(let job, _): return job
            }
        }

        var succeeded: Bool {
            switch self {
            case .repaired, .watchRemoved, .appReset: return true
            case .repairNeedsNewPairing, .cancelled, .failed: return false
            }
        }

        var message: String {
            switch self {
            case .repaired:
                return "The login link is in place."
            case .repairNeedsNewPairing:
                return "This Mac no longer has your watch's certificates. Remove the watch and pair it again."
            case .watchRemoved:
                return "Watch removed."
            case .appReset:
                return "WatchUnlock was reset. To uninstall it, move it to the Trash, and remove WatchUnlock from your watch."
            case .cancelled(let job):
                return "\(job) cancelled. " + Self.nothingChanged(job)
            case .failed(let job, let reason):
                return "\(reason) " + Self.nothingChanged(job)
            }
        }

        private static func nothingChanged(_ job: Job) -> String {
            job == .repair ? "Nothing was changed." : "Nothing was removed."
        }
    }

    enum State: Equatable {
        case idle
        /// The admin prompt is open; local state is untouched.
        case waitingForAdmin(Job)
        case finished(Outcome)
    }

    enum Event: Equatable {
        case start(Job, Reality)
        case adminSucceeded
        case adminCancelled
        case adminFailed(String)
        /// Back to idle, forgetting the last outcome.
        case clear
    }

    enum Action: Equatable {
        /// Unregister the card and record desired = inactive (UNLOCK-26, MAC-16).
        case removeCard
        case registerAgent
        /// The admin prompt for `sc_auth pair`; the shell adds the card only for
        /// the pair itself and removes it after (MAC-16).
        case runScAuthPair(hashHex: String)
        /// The admin prompt for `sc_auth unpair`.
        case runScAuthUnpair(hashHex: String)
        /// Session key, typing switch, watch name, counters, certificates and the
        /// saved login key hash.
        case deleteWatchState
        /// Everything WatchUnlock put on this Mac: the above, the agent, the
        /// login item, the storage folder and the app's defaults.
        case deleteAllLocalState
    }

    private(set) var state: State

    init(state: State = .idle) {
        self.state = state
    }

    var isBusy: Bool {
        if case .waitingForAdmin = state { return true }
        return false
    }

    var didReset: Bool { state == .finished(.appReset) }

    /// The last outcome's sentence, shown only under the job that produced it.
    func message(for job: Job) -> String? {
        guard case .finished(let outcome) = state, outcome.job == job else { return nil }
        if outcome == .watchRemoved { return nil } // the window moves on; no sentence
        return outcome.message
    }

    mutating func handle(_ event: Event) -> [Action] {
        switch (state, event) {
        case (_, .clear):
            state = .idle
            return []

        case (.waitingForAdmin, .start):
            return []

        case (.idle, .start(let job, let reality)), (.finished, .start(let job, let reality)):
            return start(job, reality)

        case (.waitingForAdmin(let job), .adminSucceeded):
            switch job {
            case .repair:
                state = .finished(.repaired)
                return []
            case .removeWatch:
                state = .finished(.watchRemoved)
                return [.deleteWatchState]
            case .resetApp:
                state = .finished(.appReset)
                return [.deleteAllLocalState]
            }

        case (.waitingForAdmin(let job), .adminCancelled):
            state = .finished(.cancelled(job))
            return []

        case (.waitingForAdmin(let job), .adminFailed(let reason)):
            state = .finished(.failed(job, reason))
            return []

        case (.idle, .adminSucceeded), (.idle, .adminCancelled), (.idle, .adminFailed),
             (.finished, .adminSucceeded), (.finished, .adminCancelled), (.finished, .adminFailed):
            return []
        }
    }

    private mutating func start(_ job: Job, _ reality: Reality) -> [Action] {
        switch job {
        case .repair:
            guard reality.certificatesSaved, let hash = reality.loginKeyHash else {
                state = .finished(.repairNeedsNewPairing)
                return [.removeCard]
            }
            if reality.scAuthPaired {
                state = .finished(.repaired)
                return [.removeCard, .registerAgent]
            }
            state = .waitingForAdmin(.repair)
            return [.removeCard, .registerAgent, .runScAuthPair(hashHex: hash)]

        case .removeWatch, .resetApp:
            let delete: Action = job == .removeWatch ? .deleteWatchState : .deleteAllLocalState
            if let hash = reality.loginKeyHash, reality.scAuthPaired {
                state = .waitingForAdmin(job)
                return [.removeCard, .runScAuthUnpair(hashHex: hash)]
            }
            state = .finished(job == .removeWatch ? .watchRemoved : .appReset)
            return [.removeCard, delete]
        }
    }
}
