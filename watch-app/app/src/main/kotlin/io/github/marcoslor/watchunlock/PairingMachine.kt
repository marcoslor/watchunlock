package io.github.marcoslor.watchunlock

/**
 * Pure state machine for pairing on the watch (docs/specs/pairing.md).
 *
 * Implements the spec's 5 states (Idle, Committed, Revealed, Confirmed,
 * Rejected), the 120 s timeout, and PAIR-7 ("Replace {old Mac}?" before
 * showing the code when already paired).
 */
object PairingMachine {
    const val TIMEOUT_MS = 120_000L

    enum class State {
        IDLE,
        COMMITTED,
        REVEALED,
        CONFIRMED,
        REJECTED,
    }

    sealed class Event {
        data object OpenWindow : Event()
        data class PairHello(val windowOpen: Boolean) : Event()
        data class PairKey(val windowOpen: Boolean, val alreadyPaired: Boolean) : Event()
        data object Confirm : Event()
        data object Reject : Event()
        data object PairFinishPoll : Event()
        data object Timeout120s : Event()
    }

    sealed class Action {
        data object AnswerCommit : Action()
        data class AnswerReveal(val askReplaceFirst: Boolean) : Action()
        data object RefusePairKey : Action()
        data object RefusePairClosed : Action()
        data object StoreSessionKeys : Action()
        data class AnswerFinish(val status: Int, val macWithKMac: Boolean) : Action()
    }

    data class Result(val state: State, val actions: List<Action>)

    fun step(state: State, event: Event): Result = when (state) {
        State.IDLE -> when (event) {
            Event.OpenWindow -> Result(State.IDLE, emptyList())
            is Event.PairHello -> {
                if (event.windowOpen) Result(State.COMMITTED, listOf(Action.AnswerCommit))
                else Result(State.IDLE, listOf(Action.RefusePairClosed))
            }
            is Event.PairKey -> Result(State.IDLE, listOf(Action.RefusePairKey))
            Event.Confirm, Event.Reject, Event.Timeout120s -> Result(State.IDLE, emptyList())
            Event.PairFinishPoll -> Result(State.IDLE, listOf(Action.AnswerFinish(0, macWithKMac = false)))
        }

        State.COMMITTED -> when (event) {
            Event.OpenWindow -> Result(State.IDLE, emptyList())
            is Event.PairHello -> {
                if (event.windowOpen) Result(State.COMMITTED, listOf(Action.AnswerCommit))
                else Result(State.IDLE, listOf(Action.RefusePairClosed))
            }
            is Event.PairKey -> {
                if (event.windowOpen) Result(State.REVEALED, listOf(Action.AnswerReveal(event.alreadyPaired)))
                else Result(State.IDLE, listOf(Action.RefusePairClosed))
            }
            Event.Confirm, Event.Reject -> Result(State.COMMITTED, emptyList())
            Event.PairFinishPoll -> Result(State.COMMITTED, listOf(Action.AnswerFinish(0, macWithKMac = false)))
            Event.Timeout120s -> Result(State.IDLE, emptyList())
        }

        State.REVEALED -> when (event) {
            Event.OpenWindow -> Result(State.IDLE, emptyList())
            is Event.PairHello -> {
                if (event.windowOpen) Result(State.COMMITTED, listOf(Action.AnswerCommit))
                else Result(State.IDLE, listOf(Action.RefusePairClosed))
            }
            is Event.PairKey -> Result(State.REVEALED, listOf(Action.RefusePairKey))
            Event.Confirm -> Result(State.CONFIRMED, listOf(Action.StoreSessionKeys))
            Event.Reject -> Result(State.REJECTED, emptyList())
            Event.PairFinishPoll -> Result(State.REVEALED, listOf(Action.AnswerFinish(0, macWithKMac = false)))
            Event.Timeout120s -> Result(State.IDLE, emptyList())
        }

        State.CONFIRMED -> when (event) {
            Event.OpenWindow -> Result(State.IDLE, emptyList())
            is Event.PairHello -> {
                if (event.windowOpen) Result(State.COMMITTED, listOf(Action.AnswerCommit))
                else Result(State.CONFIRMED, listOf(Action.RefusePairClosed))
            }
            is Event.PairKey -> Result(State.CONFIRMED, listOf(Action.RefusePairKey))
            Event.Confirm, Event.Reject, Event.Timeout120s -> Result(State.CONFIRMED, emptyList())
            Event.PairFinishPoll -> Result(State.CONFIRMED, listOf(Action.AnswerFinish(1, macWithKMac = true)))
        }

        State.REJECTED -> when (event) {
            Event.OpenWindow -> Result(State.IDLE, emptyList())
            is Event.PairHello -> {
                if (event.windowOpen) Result(State.COMMITTED, listOf(Action.AnswerCommit))
                else Result(State.REJECTED, listOf(Action.RefusePairClosed))
            }
            is Event.PairKey -> Result(State.REJECTED, listOf(Action.RefusePairKey))
            Event.Confirm, Event.Reject -> Result(State.REJECTED, emptyList())
            Event.PairFinishPoll -> Result(State.REJECTED, listOf(Action.AnswerFinish(2, macWithKMac = false)))
            Event.Timeout120s -> Result(State.IDLE, emptyList())
        }
    }
}
