package io.github.marcoslor.watchunlock

/**
 * Pure state machine for the watch's 15 s approval window (docs/specs/watch-app.md).
 *
 * State transitions follow `(state, event) -> (state, actions)` exhaustively so
 * every cell in the spec's table is tested in K1 without Android dependencies.
 */
object ApprovalWindowMachine {
    const val WINDOW_MS = 15_000L

    sealed class State {
        data object Closed : State() { override fun toString() = "Closed" }
        data class Open(val untilMs: Long) : State()
    }

    sealed class Event {
        data class ApproveAllowed(val nowMs: Long) : Event()
        data class ApproveRefused(val reasons: List<String>) : Event()
        data class SignOrEcdh(val nowMs: Long, val gatesDecision: GatesDecision) : Event()
        data class Elapsed(val nowMs: Long) : Event()
        data object LinkDropped : Event()
        data object PauseOn : Event()
    }

    data class GatesDecision(val allowed: Boolean, val reasons: List<String>)

    sealed class Action {
        data object PlayUnlockHaptic : Action()
        data object ReplyApproved : Action()
        data class ReplyRefused(val reason: String) : Action()
        data object ServeCrypto : Action()
        /** Hold the CPU awake until [untilMs] (WATCH-13): SIGN and ECDH follow within seconds, often in ambient mode. */
        data class KeepAwake(val untilMs: Long) : Action()
        /** The window closed; release the wake lock. */
        data object AllowSleep : Action()
    }

    data class Result(val state: State, val actions: List<Action>)

    fun step(state: State, event: Event): Result = when (state) {
        is State.Closed -> when (event) {
            is Event.ApproveAllowed -> Result(
                State.Open(event.nowMs + WINDOW_MS),
                listOf(Action.KeepAwake(event.nowMs + WINDOW_MS), Action.PlayUnlockHaptic, Action.ReplyApproved),
            )
            is Event.ApproveRefused -> Result(
                State.Closed,
                listOf(Action.ReplyRefused(formatGateReasons(event.reasons))),
            )
            is Event.SignOrEcdh -> {
                val reason = if (!event.gatesDecision.allowed) {
                    formatGateReasons(event.gatesDecision.reasons)
                } else {
                    "gate:not-approved"
                }
                Result(State.Closed, listOf(Action.ReplyRefused(reason)))
            }
            is Event.Elapsed, Event.LinkDropped, Event.PauseOn -> Result(State.Closed, emptyList())
        }

        is State.Open -> when (event) {
            is Event.ApproveAllowed -> Result(
                State.Open(event.nowMs + WINDOW_MS),
                listOf(Action.KeepAwake(event.nowMs + WINDOW_MS), Action.PlayUnlockHaptic, Action.ReplyApproved),
            )
            is Event.ApproveRefused -> Result(
                state,
                listOf(Action.ReplyRefused(formatGateReasons(event.reasons))),
            )
            is Event.SignOrEcdh -> {
                if (!event.gatesDecision.allowed) {
                    Result(state, listOf(Action.ReplyRefused(formatGateReasons(event.reasonsOrEmpty()))))
                } else if (event.nowMs > state.untilMs) {
                    Result(State.Closed, listOf(Action.AllowSleep, Action.ReplyRefused("gate:not-approved")))
                } else {
                    Result(state, listOf(Action.ServeCrypto))
                }
            }
            is Event.Elapsed -> {
                if (event.nowMs > state.untilMs) Result(State.Closed, listOf(Action.AllowSleep))
                else Result(state, emptyList())
            }
            Event.LinkDropped, Event.PauseOn -> Result(State.Closed, listOf(Action.AllowSleep))
        }
    }

    private fun Event.SignOrEcdh.reasonsOrEmpty(): List<String> = gatesDecision.reasons

    fun formatGateReasons(reasons: List<String>): String =
        if (reasons.isEmpty()) "gate:refused"
        else if (reasons.size == 1 && reasons[0].startsWith("gate:")) reasons[0]
        else "gate:${reasons.joinToString(",")}"
}
