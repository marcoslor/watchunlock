import Foundation

/// Pure state machine for Mac-side pairing UI (PAIR-1, PAIR-2, PAIR-6).
struct MacPairingMachine: Equatable {
    enum State: Equatable {
        case idle
        case bluetoothDenied
        case lookingForWatch
        case codeShown(code: String, watchName: String)
        case paired(watchName: String)
        case declined
        case timedOut
        case failed
    }

    enum Event: Equatable {
        case start(bluetoothAuthorized: Bool)
        case bluetoothGranted
        case bluetoothDenied
        case codeReceived(code: String, watchName: String)
        case confirmed(watchName: String)
        case declined
        case timedOut
        case failed
        case tryAgain(bluetoothAuthorized: Bool)
    }

    private(set) var state: State = .idle

    mutating func handle(_ event: Event) -> State {
        switch (state, event) {
        case (.idle, .start(let authorized)),
             (.bluetoothDenied, .tryAgain(let authorized)),
             (.declined, .tryAgain(let authorized)),
             (.timedOut, .tryAgain(let authorized)),
             (.failed, .tryAgain(let authorized)):
            state = authorized ? .lookingForWatch : .bluetoothDenied
        case (.bluetoothDenied, .bluetoothGranted):
            state = .lookingForWatch
        case (_, .bluetoothDenied):
            state = .bluetoothDenied
        case (.lookingForWatch, .codeReceived(let code, let watchName)):
            state = .codeShown(code: code, watchName: watchName)
        case (.codeShown, .confirmed(let watchName)):
            state = .paired(watchName: watchName)
        case (.codeShown, .declined):
            state = .declined
        case (.lookingForWatch, .timedOut), (.codeShown, .timedOut):
            state = .timedOut
        case (.lookingForWatch, .failed), (.codeShown, .failed):
            state = .failed
        default:
            break
        }
        return state
    }

    var primaryMessage: String? {
        switch state {
        case .idle: return nil
        case .bluetoothDenied: return "WatchUnlock needs Bluetooth to talk to your watch"
        case .lookingForWatch: return "Open WatchUnlock on your watch and tap Pair a Mac."
        case .codeShown: return "Tap ✓ on your watch if it shows the same code."
        case .paired: return "Paired"
        case .declined: return "Pairing was declined on your watch."
        case .timedOut: return "Nobody confirmed in time. Try again."
        case .failed: return "Could not connect to your watch. Try again."
        }
    }
}
