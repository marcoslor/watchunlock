import Foundation

/// Pure single-request retry & key-reload state machine for `WatchRemoteSigner`
/// (PROTOCOL.md: one reconnect retry on transport failure; one keychain reload
/// on unauthenticated `auth:*` error; immediate surface on watch rejection).
struct WatchRequestRetryMachine: Equatable {
    enum State: Equatable {
        case firstAttempt
        case retryingAfterReconnect
        case retryingAfterKeyReload
        case succeeded
        case failed
    }

    enum FailureKind: Equatable {
        case transport
        case unauthenticatedAuthError
        case rejectedOrOther
    }

    enum Event: Equatable {
        case attemptSucceeded
        case attemptFailed(FailureKind)
    }

    enum Action: Equatable {
        case disconnectAndRetry
        case reloadKeysAndRetry
        case returnSuccess
        case rethrowError
    }

    private(set) var state: State = .firstAttempt

    init(state: State = .firstAttempt) {
        self.state = state
    }

    mutating func handle(_ event: Event) -> Action {
        switch (state, event) {
        case (.firstAttempt, .attemptSucceeded),
             (.retryingAfterReconnect, .attemptSucceeded),
             (.retryingAfterKeyReload, .attemptSucceeded):
            state = .succeeded
            return .returnSuccess

        case (.firstAttempt, .attemptFailed(.transport)):
            state = .retryingAfterReconnect
            return .disconnectAndRetry

        case (.firstAttempt, .attemptFailed(.unauthenticatedAuthError)):
            state = .retryingAfterKeyReload
            return .reloadKeysAndRetry

        case (.firstAttempt, .attemptFailed(.rejectedOrOther)),
             (.retryingAfterReconnect, .attemptFailed),
             (.retryingAfterKeyReload, .attemptFailed),
             (.succeeded, _),
             (.failed, _):
            state = .failed
            return .rethrowError
        }
    }
}
