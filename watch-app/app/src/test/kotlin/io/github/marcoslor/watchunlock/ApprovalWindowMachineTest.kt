package io.github.marcoslor.watchunlock

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Transition-by-transition tests for [ApprovalWindowMachine] against the table
 * in docs/specs/watch-app.md (WATCH-2, WATCH-3, UNLOCK-6, UNLOCK-15).
 */
class ApprovalWindowMachineTest {
    private val allowed = ApprovalWindowMachine.GatesDecision(true, emptyList())

    @Test fun closedApproveAllowedOpens15sWindowPlaysHapticAndReplies() {
        val res = ApprovalWindowMachine.step(
            ApprovalWindowMachine.State.Closed,
            ApprovalWindowMachine.Event.ApproveAllowed(nowMs = 1_000),
        )
        assertEquals(ApprovalWindowMachine.State.Open(16_000), res.state)
        assertEquals(
            listOf(
                ApprovalWindowMachine.Action.KeepAwake(untilMs = 16_000),
                ApprovalWindowMachine.Action.PlayUnlockHaptic,
                ApprovalWindowMachine.Action.ReplyApproved,
            ),
            res.actions,
        )
    }

    @Test fun closedApproveRefusedStaysClosedAndRepliesReason() {
        val res = ApprovalWindowMachine.step(
            ApprovalWindowMachine.State.Closed,
            ApprovalWindowMachine.Event.ApproveRefused(listOf("off-body", "bedtime")),
        )
        assertEquals(ApprovalWindowMachine.State.Closed, res.state)
        assertEquals(
            listOf(ApprovalWindowMachine.Action.ReplyRefused("gate:off-body,bedtime")),
            res.actions,
        )
    }

    @Test fun closedSignOrEcdhRefusesNotApproved() {
        val res = ApprovalWindowMachine.step(
            ApprovalWindowMachine.State.Closed,
            ApprovalWindowMachine.Event.SignOrEcdh(nowMs = 5_000, gatesDecision = allowed),
        )
        assertEquals(ApprovalWindowMachine.State.Closed, res.state)
        assertEquals(
            listOf(ApprovalWindowMachine.Action.ReplyRefused("gate:not-approved")),
            res.actions,
        )
    }

    @Test fun closedSignOrEcdhWithBlockedGateRefusesWithGateReason() {
        val res = ApprovalWindowMachine.step(
            ApprovalWindowMachine.State.Closed,
            ApprovalWindowMachine.Event.SignOrEcdh(
                nowMs = 5_000,
                gatesDecision = ApprovalWindowMachine.GatesDecision(false, listOf("paused")),
            ),
        )
        assertEquals(ApprovalWindowMachine.State.Closed, res.state)
        assertEquals(
            listOf(ApprovalWindowMachine.Action.ReplyRefused("gate:paused")),
            res.actions,
        )
    }

    @Test fun closedIgnoresElapsedLinkDropAndPauseOn() {
        for (ev in listOf(
            ApprovalWindowMachine.Event.Elapsed(10_000),
            ApprovalWindowMachine.Event.LinkDropped,
            ApprovalWindowMachine.Event.PauseOn,
        )) {
            val res = ApprovalWindowMachine.step(ApprovalWindowMachine.State.Closed, ev)
            assertEquals(ApprovalWindowMachine.State.Closed, res.state)
            assertTrue(res.actions.isEmpty())
        }
    }

    @Test fun openApproveAllowedExtendsWindowAndPlaysHaptic() {
        val res = ApprovalWindowMachine.step(
            ApprovalWindowMachine.State.Open(untilMs = 16_000),
            ApprovalWindowMachine.Event.ApproveAllowed(nowMs = 5_000),
        )
        assertEquals(ApprovalWindowMachine.State.Open(untilMs = 20_000), res.state)
        assertEquals(
            listOf(
                ApprovalWindowMachine.Action.KeepAwake(untilMs = 20_000),
                ApprovalWindowMachine.Action.PlayUnlockHaptic,
                ApprovalWindowMachine.Action.ReplyApproved,
            ),
            res.actions,
        )
    }

    @Test fun openApproveRefusedKeepsStateAndRepliesReason() {
        val open = ApprovalWindowMachine.State.Open(untilMs = 16_000)
        val res = ApprovalWindowMachine.step(
            open,
            ApprovalWindowMachine.Event.ApproveRefused(listOf("rssi(-85<-80)")),
        )
        assertEquals(open, res.state)
        assertEquals(
            listOf(ApprovalWindowMachine.Action.ReplyRefused("gate:rssi(-85<-80)")),
            res.actions,
        )
    }

    @Test fun openSignOrEcdhInsideWindowWithGatesAllowedServesCrypto() {
        val open = ApprovalWindowMachine.State.Open(untilMs = 16_000)
        val res = ApprovalWindowMachine.step(
            open,
            ApprovalWindowMachine.Event.SignOrEcdh(nowMs = 16_000, gatesDecision = allowed),
        )
        assertEquals(open, res.state)
        assertEquals(listOf(ApprovalWindowMachine.Action.ServeCrypto), res.actions)
    }

    @Test fun openSignOrEcdhWithGateFailureRefusesWithGateReason() {
        val open = ApprovalWindowMachine.State.Open(untilMs = 16_000)
        val res = ApprovalWindowMachine.step(
            open,
            ApprovalWindowMachine.Event.SignOrEcdh(
                nowMs = 10_000,
                gatesDecision = ApprovalWindowMachine.GatesDecision(false, listOf("off-body")),
            ),
        )
        assertEquals(open, res.state)
        assertEquals(
            listOf(ApprovalWindowMachine.Action.ReplyRefused("gate:off-body")),
            res.actions,
        )
    }

    @Test fun openSignOrEcdhAfter15sClosesAndRefusesNotApproved() {
        val open = ApprovalWindowMachine.State.Open(untilMs = 16_000)
        val res = ApprovalWindowMachine.step(
            open,
            ApprovalWindowMachine.Event.SignOrEcdh(nowMs = 16_001, gatesDecision = allowed),
        )
        assertEquals(ApprovalWindowMachine.State.Closed, res.state)
        assertEquals(
            listOf(
                ApprovalWindowMachine.Action.AllowSleep,   // WATCH-13
                ApprovalWindowMachine.Action.ReplyRefused("gate:not-approved"),
            ),
            res.actions,
        )
    }

    @Test fun openElapsedAfter15sCloses() {
        val open = ApprovalWindowMachine.State.Open(untilMs = 16_000)
        val before = ApprovalWindowMachine.step(open, ApprovalWindowMachine.Event.Elapsed(16_000))
        assertEquals(open, before.state)
        val after = ApprovalWindowMachine.step(open, ApprovalWindowMachine.Event.Elapsed(16_001))
        assertEquals(ApprovalWindowMachine.State.Closed, after.state)
    }

    @Test fun openLinkDroppedAndPauseOnCloseWindow() {
        val open = ApprovalWindowMachine.State.Open(untilMs = 16_000)
        assertEquals(
            ApprovalWindowMachine.State.Closed,
            ApprovalWindowMachine.step(open, ApprovalWindowMachine.Event.LinkDropped).state,
        )
        assertEquals(
            ApprovalWindowMachine.State.Closed,
            ApprovalWindowMachine.step(open, ApprovalWindowMachine.Event.PauseOn).state,
        )
    }

    // WATCH-13: SIGN and ECDH follow an approval within a few seconds, often while
    // the watch is in ambient mode. The CPU stays awake for the window, and only then.

    @Test fun everyWayOutOfAnOpenWindowLetsTheWatchSleep() {
        val open = ApprovalWindowMachine.State.Open(untilMs = 16_000)
        val allowSleep = listOf(ApprovalWindowMachine.Action.AllowSleep)
        assertEquals(allowSleep, ApprovalWindowMachine.step(open, ApprovalWindowMachine.Event.Elapsed(16_001)).actions)
        assertEquals(allowSleep, ApprovalWindowMachine.step(open, ApprovalWindowMachine.Event.LinkDropped).actions)
        assertEquals(allowSleep, ApprovalWindowMachine.step(open, ApprovalWindowMachine.Event.PauseOn).actions)
        assertEquals(
            listOf(ApprovalWindowMachine.Action.AllowSleep, ApprovalWindowMachine.Action.ReplyRefused("gate:not-approved")),
            ApprovalWindowMachine.step(open, ApprovalWindowMachine.Event.SignOrEcdh(16_001, allowed)).actions,
        )
    }

    @Test fun anOpenWindowThatStaysOpenKeepsTheWakeLockAsItIs() {
        val open = ApprovalWindowMachine.State.Open(untilMs = 16_000)
        assertEquals(emptyList<ApprovalWindowMachine.Action>(),
            ApprovalWindowMachine.step(open, ApprovalWindowMachine.Event.Elapsed(16_000)).actions)
        assertEquals(listOf(ApprovalWindowMachine.Action.ServeCrypto),
            ApprovalWindowMachine.step(open, ApprovalWindowMachine.Event.SignOrEcdh(5_000, allowed)).actions)
    }

    @Test fun aClosedWindowNeverTakesOrDropsTheWakeLock() {
        val closed = ApprovalWindowMachine.State.Closed
        for (e in listOf(
            ApprovalWindowMachine.Event.ApproveRefused(listOf("gate:off-wrist")),
            ApprovalWindowMachine.Event.SignOrEcdh(1_000, allowed),
            ApprovalWindowMachine.Event.Elapsed(1_000),
            ApprovalWindowMachine.Event.LinkDropped,
            ApprovalWindowMachine.Event.PauseOn,
        )) {
            val actions = ApprovalWindowMachine.step(closed, e).actions
            assertTrue(actions.none { it is ApprovalWindowMachine.Action.KeepAwake || it == ApprovalWindowMachine.Action.AllowSleep })
        }
    }
}
