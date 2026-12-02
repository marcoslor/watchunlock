package io.github.marcoslor.watchunlock

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Transition-by-transition tests for [PairingMachine] against the table in
 * docs/specs/pairing.md (PAIR-3, PAIR-7).
 */
class PairingMachineTest {
    @Test fun idleTransitions() {
        val s = PairingMachine.State.IDLE
        val helloOpen = PairingMachine.step(s, PairingMachine.Event.PairHello(windowOpen = true))
        assertEquals(PairingMachine.State.COMMITTED, helloOpen.state)
        assertEquals(listOf(PairingMachine.Action.AnswerCommit), helloOpen.actions)

        val helloClosed = PairingMachine.step(s, PairingMachine.Event.PairHello(windowOpen = false))
        assertEquals(s, helloClosed.state)
        assertEquals(listOf(PairingMachine.Action.RefusePairClosed), helloClosed.actions)

        val key = PairingMachine.step(s, PairingMachine.Event.PairKey(windowOpen = true, alreadyPaired = false))
        assertEquals(s, key.state)
        assertEquals(listOf(PairingMachine.Action.RefusePairKey), key.actions)

        val poll = PairingMachine.step(s, PairingMachine.Event.PairFinishPoll)
        assertEquals(s, poll.state)
        assertEquals(listOf(PairingMachine.Action.AnswerFinish(0, macWithKMac = false)), poll.actions)

        for (ev in listOf(PairingMachine.Event.Confirm, PairingMachine.Event.Reject, PairingMachine.Event.Timeout120s)) {
            val res = PairingMachine.step(s, ev)
            assertEquals(s, res.state)
            assertTrue(res.actions.isEmpty())
        }
    }

    @Test fun committedTransitionsAndPair7ReplacePrompt() {
        val s = PairingMachine.State.COMMITTED
        assertEquals(
            PairingMachine.State.COMMITTED,
            PairingMachine.step(s, PairingMachine.Event.PairHello(windowOpen = true)).state,
        )

        val revealFresh = PairingMachine.step(s, PairingMachine.Event.PairKey(windowOpen = true, alreadyPaired = false))
        assertEquals(PairingMachine.State.REVEALED, revealFresh.state)
        assertEquals(listOf(PairingMachine.Action.AnswerReveal(askReplaceFirst = false)), revealFresh.actions)

        val revealReplace = PairingMachine.step(s, PairingMachine.Event.PairKey(windowOpen = true, alreadyPaired = true))
        assertEquals(PairingMachine.State.REVEALED, revealReplace.state)
        assertEquals(listOf(PairingMachine.Action.AnswerReveal(askReplaceFirst = true)), revealReplace.actions)

        assertEquals(
            PairingMachine.State.IDLE,
            PairingMachine.step(s, PairingMachine.Event.Timeout120s).state,
        )
        assertEquals(
            listOf(PairingMachine.Action.AnswerFinish(0, macWithKMac = false)),
            PairingMachine.step(s, PairingMachine.Event.PairFinishPoll).actions,
        )
    }

    @Test fun revealedTransitions() {
        val s = PairingMachine.State.REVEALED
        assertEquals(
            PairingMachine.State.COMMITTED,
            PairingMachine.step(s, PairingMachine.Event.PairHello(windowOpen = true)).state,
        )
        assertEquals(
            listOf(PairingMachine.Action.RefusePairKey),
            PairingMachine.step(s, PairingMachine.Event.PairKey(windowOpen = true, alreadyPaired = false)).actions,
        )
        val confirm = PairingMachine.step(s, PairingMachine.Event.Confirm)
        assertEquals(PairingMachine.State.CONFIRMED, confirm.state)
        assertEquals(listOf(PairingMachine.Action.StoreSessionKeys), confirm.actions)

        val reject = PairingMachine.step(s, PairingMachine.Event.Reject)
        assertEquals(PairingMachine.State.REJECTED, reject.state)
        assertTrue(reject.actions.isEmpty())

        assertEquals(
            listOf(PairingMachine.Action.AnswerFinish(0, macWithKMac = false)),
            PairingMachine.step(s, PairingMachine.Event.PairFinishPoll).actions,
        )
        assertEquals(
            PairingMachine.State.IDLE,
            PairingMachine.step(s, PairingMachine.Event.Timeout120s).state,
        )
    }

    @Test fun confirmedTransitions() {
        val s = PairingMachine.State.CONFIRMED
        val finish = PairingMachine.step(s, PairingMachine.Event.PairFinishPoll)
        assertEquals(s, finish.state)
        assertEquals(listOf(PairingMachine.Action.AnswerFinish(1, macWithKMac = true)), finish.actions)

        val newPair = PairingMachine.step(s, PairingMachine.Event.PairHello(windowOpen = true))
        assertEquals(PairingMachine.State.COMMITTED, newPair.state)
        assertEquals(listOf(PairingMachine.Action.AnswerCommit), newPair.actions)

        assertEquals(
            listOf(PairingMachine.Action.RefusePairKey),
            PairingMachine.step(s, PairingMachine.Event.PairKey(windowOpen = true, alreadyPaired = true)).actions,
        )
    }

    @Test fun rejectedTransitions() {
        val s = PairingMachine.State.REJECTED
        val finish = PairingMachine.step(s, PairingMachine.Event.PairFinishPoll)
        assertEquals(s, finish.state)
        assertEquals(listOf(PairingMachine.Action.AnswerFinish(2, macWithKMac = false)), finish.actions)

        assertEquals(
            PairingMachine.State.COMMITTED,
            PairingMachine.step(s, PairingMachine.Event.PairHello(windowOpen = true)).state,
        )
        assertEquals(
            PairingMachine.State.IDLE,
            PairingMachine.step(s, PairingMachine.Event.Timeout120s).state,
        )
    }
}
