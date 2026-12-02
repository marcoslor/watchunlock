import Foundation

/// Pure state machine for the Setup window (MAC-4, MAC-5, MAC-9, specs/mac-app.md).
struct SetupStepMachine: Equatable {
    enum Step: String, CaseIterable, Codable, Equatable {
        case welcome
        case watchApp
        case pair
        case loginLink
        case typing
        case tryIt
        case done

        var title: String {
            switch self {
            case .welcome: return "Welcome"
            case .watchApp: return "Get the watch app"
            case .pair: return "Pair"
            case .loginLink: return "Link to your login"
            case .typing: return "Allow typing"
            case .tryIt: return "Try it"
            case .done: return "You're set"
            }
        }

        var index: Int {
            Self.allCases.firstIndex(of: self) ?? 0
        }

        /// The steps the indicator counts: all but You're set (MAC-19).
        static let numberedCount = allCases.count - 1

        /// 1-based position in the step indicator; nil for You're set (MAC-19).
        var number: Int? {
            self == .done ? nil : index + 1
        }

        /// "Step 3 of 6" (MAC-19).
        var progressLabel: String? {
            number.map { "Step \($0) of \(Self.numberedCount)" }
        }

        /// The step's title in the setup window (UX.md §5, MAC-19).
        var heading: String {
            switch self {
            case .welcome: return "Unlock your Mac with your watch"
            case .watchApp: return "Get the watch app"
            case .pair: return "Pair your watch"
            case .loginLink: return "Link to your login"
            case .typing: return "Allow typing"
            case .tryIt: return "Try it"
            case .done: return "You're set"
            }
        }

        /// The step's one line under its title (UX.md §5, MAC-19).
        var summary: String {
            switch self {
            case .welcome:
                return "Touch your Mac while you wear your watch. Your watch approves, and your Mac unlocks."
            case .watchApp:
                return "Install WatchUnlock on your watch from a computer."
            case .pair:
                return "Open WatchUnlock on your watch and tap Pair a Mac."
            case .loginLink:
                return "Approve on your watch, then enter your Mac password once to add your watch as a way to unlock."
            case .typing:
                return "After your watch approves, WatchUnlock types a placeholder PIN on the lock screen. macOS calls this Accessibility."
            case .tryIt:
                return "Lock your Mac with ⌃⌘Q, then press any key."
            case .done:
                return "Touch your locked Mac while wearing your unlocked watch to unlock it."
            }
        }
    }

    /// Snapshot of actual OS/Keychain reality used to heal stale or mismatched
    /// persisted setup state across app quits, crashes, or external resets (MAC-4).
    ///
    /// The card itself is out between attempts (UNLOCK-26), so the login link is
    /// the saved certificates plus the `sc_auth` pairing, never the card.
    struct SystemReality: Equatable {
        var isPaired: Bool
        var certificatesSaved: Bool
        var scAuthLinked: Bool
        var axTrusted: Bool
        var unlockedSinceTryItBegan: Bool

        var hasLoginLink: Bool { certificatesSaved && scAuthLinked }

        init(isPaired: Bool, certificatesSaved: Bool, scAuthLinked: Bool, axTrusted: Bool, unlockedSinceTryItBegan: Bool) {
            self.isPaired = isPaired
            self.certificatesSaved = certificatesSaved
            self.scAuthLinked = scAuthLinked
            self.axTrusted = axTrusted
            self.unlockedSinceTryItBegan = unlockedSinceTryItBegan
        }

    }

    enum Event: Equatable {
        case advance
        case back
        case pairSucceeded
        case loginLinkSucceeded
        case accessibilityGranted
        case unlockedByWatch
        case skipTryIt
        case startOverToPair
        /// MAC-6, MAC-22: Reset removed everything; setup starts at Welcome.
        case appReset
        case reconcile(SystemReality)
    }

    private(set) var step: Step
    private(set) var pairCompleted: Bool

    init(step: Step = .welcome, pairCompleted: Bool = false) {
        self.step = step
        self.pairCompleted = pairCompleted
    }

    var canGoBack: Bool {
        // Back is allowed until Pair succeeds (docs/specs/mac-app.md).
        !pairCompleted && step != .welcome && step != .done
    }

    mutating func handle(_ event: Event) -> Step {
        switch (step, event) {
        case (_, .startOverToPair):
            pairCompleted = false
            step = .pair

        case (_, .appReset):
            pairCompleted = false
            step = .welcome

        case (_, .reconcile(let reality)):
            reconcile(with: reality)

        case (.welcome, .advance):
            step = .watchApp
        case (.watchApp, .advance):
            step = .pair
        case (.watchApp, .back):
            if canGoBack { step = .welcome }
        case (.pair, .back):
            if canGoBack { step = .watchApp }
        case (.pair, .pairSucceeded):
            pairCompleted = true
            step = .loginLink
        case (.loginLink, .loginLinkSucceeded):
            step = .typing
        case (.typing, .accessibilityGranted):
            step = .tryIt
        case (.tryIt, .unlockedByWatch), (.tryIt, .skipTryIt):
            step = .done
        default:
            break
        }
        return step
    }

    private mutating func reconcile(with reality: SystemReality) {
        guard reality.isPaired else {
            // Session key is absent: never trap the user past `.pair` with Back disabled,
            // and never show `.done` ("You're set") when unpaired.
            pairCompleted = false
            switch step {
            case .welcome, .watchApp, .pair:
                break
            case .loginLink, .typing, .tryIt:
                step = .pair
            case .done:
                step = .welcome
            }
            return
        }

        // Session key IS present in Keychain: heal forward or backward if reality diverged while quit.
        pairCompleted = true
        switch step {
        case .welcome, .watchApp, .pair:
            if reality.hasLoginLink && reality.axTrusted {
                step = .done
            } else if reality.hasLoginLink {
                step = .typing
            } else {
                step = .loginLink
            }

        case .loginLink:
            if reality.hasLoginLink {
                step = reality.axTrusted ? .tryIt : .typing
            }

        case .typing:
            if !reality.hasLoginLink {
                step = .loginLink
            } else if reality.axTrusted {
                step = .tryIt
            }

        case .tryIt:
            if !reality.hasLoginLink {
                step = .loginLink
            } else if !reality.axTrusted {
                step = .typing
            } else if reality.unlockedSinceTryItBegan {
                step = .done
            }

        case .done:
            // Post-setup revocations (Accessibility, certificates, sc_auth, watch reset) surface via
            // Needs attention in the menu bar and Settings rather than re-opening the wizard.
            break
        }
    }
}
