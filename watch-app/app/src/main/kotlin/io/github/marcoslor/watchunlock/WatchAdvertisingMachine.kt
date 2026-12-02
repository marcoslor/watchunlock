package io.github.marcoslor.watchunlock

/**
 * Pure state machine for Watch BLE advertising & battery gating (WATCH-8).
 *
 * Advertises ONLY when:
 *   - BLE GATT server is started (`bleReady`) AND `connectedCount == 0`, AND
 *   - (`pairingWindowOpen` OR (`isPaired` AND `gatesAllowed`)).
 *
 * Replaces the ad-hoc `advertising: Boolean` flag in `WatchUnlockService`.
 */
object WatchAdvertisingMachine {
    enum class State { STOPPED, STARTING, ADVERTISING }

    sealed interface Event {
        data class Evaluate(
            val bleReady: Boolean,
            val connectedCount: Int,
            val pairingWindowOpen: Boolean,
            val isPaired: Boolean,
            val gatesAllowed: Boolean,
        ) : Event
        data object StartSucceeded : Event
        data class StartFailed(val alreadyStarted: Boolean) : Event
        data object ForceStop : Event
    }

    sealed interface Action {
        data object StartAdvertising : Action
        data object StopAdvertising : Action
    }

    data class Transition(val state: State, val actions: List<Action>)

    fun shouldAdvertise(
        bleReady: Boolean,
        connectedCount: Int,
        pairingWindowOpen: Boolean,
        isPaired: Boolean,
        gatesAllowed: Boolean,
    ): Boolean =
        bleReady && connectedCount == 0 && (pairingWindowOpen || (isPaired && gatesAllowed))

    fun step(state: State, event: Event): Transition = when (event) {
        is Event.Evaluate -> {
            val want = shouldAdvertise(
                bleReady = event.bleReady,
                connectedCount = event.connectedCount,
                pairingWindowOpen = event.pairingWindowOpen,
                isPaired = event.isPaired,
                gatesAllowed = event.gatesAllowed,
            )
            when {
                want && state == State.STOPPED -> Transition(State.STARTING, listOf(Action.StartAdvertising))
                want -> Transition(state, emptyList())
                !want && state != State.STOPPED -> Transition(State.STOPPED, listOf(Action.StopAdvertising))
                else -> Transition(State.STOPPED, emptyList())
            }
        }

        Event.StartSucceeded -> when (state) {
            State.STARTING, State.ADVERTISING -> Transition(State.ADVERTISING, emptyList())
            State.STOPPED -> Transition(State.STOPPED, listOf(Action.StopAdvertising))
        }

        is Event.StartFailed -> {
            if (event.alreadyStarted) {
                Transition(State.ADVERTISING, emptyList())
            } else {
                Transition(State.STOPPED, emptyList())
            }
        }

        Event.ForceStop -> when (state) {
            State.STOPPED -> Transition(State.STOPPED, emptyList())
            State.STARTING, State.ADVERTISING -> Transition(State.STOPPED, listOf(Action.StopAdvertising))
        }
    }
}
