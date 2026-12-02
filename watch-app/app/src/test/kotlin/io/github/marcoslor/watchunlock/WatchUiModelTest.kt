package io.github.marcoslor.watchunlock

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Tests [WatchUiModel]: the pure mapping from the app's state to what the
 * Compose screens draw (WATCH-1, WATCH-9, WATCH-10, WATCH-11, PAIR-3, PAIR-7).
 */
class WatchUiModelTest {
    private fun display(
        nearby: Boolean = true,
        screenLock: Boolean = true,
        mac: String? = "MacBook Pro",
    ) = WatchStatus.resolve(
        WatchStatus.Input(
            nearbyPermissionGranted = nearby,
            hasScreenLock = screenLock,
            pairedMacName = mac,
            paused = false,
            onBody = true,
            keyguardLocked = false,
            bedtimeMode = false,
            theaterMode = false,
            batterySaver = false,
        ),
    )

    // ---- Home rows (UX.md §4, WATCH-10) ------------------------------------

    @Test fun homeFixActionFollowsTheStatusLine() {
        assertEquals(WatchUiModel.HomeAction.ALLOW_NEARBY, WatchUiModel.homeAction(display(nearby = false), "MacBook Pro"))
        assertEquals(WatchUiModel.HomeAction.ALLOW_NEARBY, WatchUiModel.homeAction(display(nearby = false, mac = null), null))
        assertEquals(WatchUiModel.HomeAction.SCREEN_LOCK, WatchUiModel.homeAction(display(screenLock = false), "MacBook Pro"))
        assertEquals(WatchUiModel.HomeAction.PAIR_MAC, WatchUiModel.homeAction(display(mac = null), null))
        assertNull(WatchUiModel.homeAction(display(), "MacBook Pro"))
    }

    // ---- Pairing (PAIR-3, PAIR-7) -------------------------------------------

    private fun pairing(
        status: PairingState.Status,
        remaining: Int = 90,
        oldMac: String? = null,
        sessionMac: String? = null,
        code: String? = null,
        pairedMac: String? = null,
    ) = WatchUiModel.pairing(status, remaining, oldMac, sessionMac, code, pairedMac)

    @Test fun pairingMapsEveryStatus() {
        assertEquals(WatchUiModel.Pairing.Waiting(90, 120), pairing(PairingState.Status.WAITING_FOR_MAC))
        assertEquals(WatchUiModel.Pairing.Replace("Old Mac"), pairing(PairingState.Status.REPLACE_PROMPT, oldMac = "Old Mac"))
        assertEquals(WatchUiModel.Pairing.Replace(null), pairing(PairingState.Status.REPLACE_PROMPT))
        assertEquals(
            WatchUiModel.Pairing.Code("Studio", "123 456"),
            pairing(PairingState.Status.CODE_SHOWN, sessionMac = "Studio", code = "123456"),
        )
        assertEquals(WatchUiModel.Pairing.Declined, pairing(PairingState.Status.REJECTED))
        assertEquals(WatchUiModel.Pairing.TimedOut, pairing(PairingState.Status.TIMED_OUT))
        assertEquals(WatchUiModel.Pairing.Paired("Studio"), pairing(PairingState.Status.CONFIRMED, pairedMac = "Studio"))
        assertEquals(WatchUiModel.Pairing.Idle, pairing(PairingState.Status.IDLE))
    }

    @Test fun codeScreenNeedsASessionWithACode() {
        // A code is shown only when the session carries one: never a blank or partial code.
        assertEquals(WatchUiModel.Pairing.Idle, pairing(PairingState.Status.CODE_SHOWN, sessionMac = "Studio", code = null))
        assertEquals(WatchUiModel.Pairing.Idle, pairing(PairingState.Status.CODE_SHOWN, sessionMac = null, code = "123456"))
    }

    @Test fun codeIsGroupedInThrees() {
        assertEquals("123 456", WatchUiModel.groupCode("123456"))
        assertEquals("012 345", WatchUiModel.groupCode("012345"))
    }

    @Test fun countdownAndRingFollowThe120sWindow() {
        assertEquals("2:00", WatchUiModel.countdown(120))
        assertEquals("1:05", WatchUiModel.countdown(65))
        assertEquals("0:09", WatchUiModel.countdown(9))
        assertEquals("0:00", WatchUiModel.countdown(-3))
        assertEquals(1f, WatchUiModel.Pairing.Waiting(120, 120).fraction, 0f)
        assertEquals(0.5f, WatchUiModel.Pairing.Waiting(60, 120).fraction, 0f)
        assertEquals(0f, WatchUiModel.Pairing.Waiting(0, 120).fraction, 0f)
        assertEquals(1f, WatchUiModel.Pairing.Waiting(500, 120).fraction, 0f)
    }

    // ---- Swipe right to go back (WATCH-9, CONV-WEAR-02) ----------------------

    private fun state(screen: WatchNavMachine.Screen) = WatchNavMachine.State(screen = screen)

    @Test fun swipeBackGoesWhereBackGoes() {
        assertEquals(WatchNavMachine.Screen.HOME, WatchUiModel.swipeBackTarget(state(WatchNavMachine.Screen.MAC_DETAIL), WatchUiModel.Pairing.Idle))
        assertEquals(WatchNavMachine.Screen.HOME, WatchUiModel.swipeBackTarget(state(WatchNavMachine.Screen.ABOUT), WatchUiModel.Pairing.Idle))
        assertEquals(WatchNavMachine.Screen.MAC_DETAIL, WatchUiModel.swipeBackTarget(state(WatchNavMachine.Screen.CONFIRM_REMOVE), WatchUiModel.Pairing.Idle))
        assertEquals(WatchNavMachine.Screen.HOME, WatchUiModel.swipeBackTarget(state(WatchNavMachine.Screen.PAIRING), WatchUiModel.Pairing.Waiting(60, 120)))
        assertEquals(WatchNavMachine.Screen.HOME, WatchUiModel.swipeBackTarget(state(WatchNavMachine.Screen.PAIRING), WatchUiModel.Pairing.TimedOut))
    }

    @Test fun rootScreensLeaveSwipeToTheSystem() {
        // Home and onboarding exit the app on Back; the system's own swipe does that.
        assertNull(WatchUiModel.swipeBackTarget(state(WatchNavMachine.Screen.HOME), WatchUiModel.Pairing.Idle))
        assertNull(WatchUiModel.swipeBackTarget(state(WatchNavMachine.Screen.ONBOARDING), WatchUiModel.Pairing.Idle))
    }

    @Test fun pairingDecisionsNeedATapNotASwipe() {
        // The code and Replace? prompts answer only with ✓ or ✕ (PAIR-3, PAIR-7).
        assertNull(WatchUiModel.swipeBackTarget(state(WatchNavMachine.Screen.PAIRING), WatchUiModel.Pairing.Code("Studio", "123 456")))
        assertNull(WatchUiModel.swipeBackTarget(state(WatchNavMachine.Screen.PAIRING), WatchUiModel.Pairing.Replace("Old Mac")))
    }
}
