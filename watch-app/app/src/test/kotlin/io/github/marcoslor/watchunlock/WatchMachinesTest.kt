package io.github.marcoslor.watchunlock

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Exhaustive unit tests for [WatchNavMachine] and [WatchAdvertisingMachine]
 * (WATCH-8, WATCH-10, WATCH-11, PAIR-3).
 */
class WatchMachinesTest {

    // ---- WatchNavMachine ----------------------------------------------------

    @Test fun launchRoutesToOnboardingOrHomeOrPairing() {
        val firstRun = WatchNavMachine.step(
            WatchNavMachine.State(),
            WatchNavMachine.Event.Launch(actionPair = false, onboardingDone = false, nearbyGranted = false),
        )
        assertEquals(WatchNavMachine.Screen.ONBOARDING, firstRun.state.screen)
        assertTrue(firstRun.actions.isEmpty())

        val normalHome = WatchNavMachine.step(
            WatchNavMachine.State(),
            WatchNavMachine.Event.Launch(actionPair = false, onboardingDone = true, nearbyGranted = true),
        )
        assertEquals(WatchNavMachine.Screen.HOME, normalHome.state.screen)
        assertEquals(listOf(WatchNavMachine.Action.StartLinkService), normalHome.actions)

        val pairIntentWithPerms = WatchNavMachine.step(
            WatchNavMachine.State(),
            WatchNavMachine.Event.Launch(actionPair = true, onboardingDone = false, nearbyGranted = true),
        )
        assertEquals(WatchNavMachine.Screen.PAIRING, pairIntentWithPerms.state.screen)
        assertEquals(
            listOf(
                WatchNavMachine.Action.StartLinkService,
                WatchNavMachine.Action.MarkOnboardingDone,
                WatchNavMachine.Action.OpenPairingWindow,
            ),
            pairIntentWithPerms.actions,
        )

        val pairIntentNeedsPerms = WatchNavMachine.step(
            WatchNavMachine.State(),
            WatchNavMachine.Event.Launch(actionPair = true, onboardingDone = false, nearbyGranted = false),
        )
        assertEquals(WatchNavMachine.Screen.PAIRING, pairIntentNeedsPerms.state.screen)
        assertEquals(
            listOf(
                WatchNavMachine.Action.MarkOnboardingDone,
                WatchNavMachine.Action.RequestNearbyPermissions,
            ),
            pairIntentNeedsPerms.actions,
        )
        val grantedOnPairScreen = WatchNavMachine.step(
            pairIntentNeedsPerms.state,
            WatchNavMachine.Event.NearbyPermissionResult(granted = true, notifGranted = true),
        )
        assertEquals(
            listOf(
                WatchNavMachine.Action.StartLinkService,
                WatchNavMachine.Action.OpenPairingWindow,
            ),
            grantedOnPairScreen.actions,
        )
    }

    @Test fun onboardingChainsNearbyThenNotificationPermissions() {
        var s = WatchNavMachine.State(screen = WatchNavMachine.Screen.ONBOARDING)

        val step1 = WatchNavMachine.step(
            s,
            WatchNavMachine.Event.ContinueOnboarding(nearbyGranted = false, notifGranted = false),
        )
        s = step1.state
        assertTrue(s.chainNotifAfterNearby)
        assertEquals(listOf(WatchNavMachine.Action.RequestNearbyPermissions), step1.actions)

        val step2 = WatchNavMachine.step(
            s,
            WatchNavMachine.Event.NearbyPermissionResult(granted = true, notifGranted = false),
        )
        s = step2.state
        assertFalse(s.chainNotifAfterNearby)
        assertEquals(WatchNavMachine.Screen.ONBOARDING, s.screen)
        assertEquals(
            listOf(
                WatchNavMachine.Action.StartLinkService,
                WatchNavMachine.Action.RequestNotificationPermission,
            ),
            step2.actions,
        )

        val step3 = WatchNavMachine.step(s, WatchNavMachine.Event.NotifPermissionResult)
        assertEquals(WatchNavMachine.Screen.HOME, step3.state.screen)
        assertEquals(listOf(WatchNavMachine.Action.MarkOnboardingDone), step3.actions)
    }

    @Test fun pairingDetailRemoveAndBackNavigation() {
        var s = WatchNavMachine.State(screen = WatchNavMachine.Screen.HOME)

        val tapPair = WatchNavMachine.step(s, WatchNavMachine.Event.TapPairMac(nearbyGranted = true))
        s = tapPair.state
        assertEquals(WatchNavMachine.Screen.PAIRING, s.screen)
        assertEquals(
            listOf(WatchNavMachine.Action.StartLinkService, WatchNavMachine.Action.OpenPairingWindow),
            tapPair.actions,
        )

        val backFromPair = WatchNavMachine.step(s, WatchNavMachine.Event.Back)
        s = backFromPair.state
        assertEquals(WatchNavMachine.Screen.HOME, s.screen)
        assertEquals(listOf(WatchNavMachine.Action.CancelPairingWindow), backFromPair.actions)

        s = WatchNavMachine.step(s, WatchNavMachine.Event.TapMacRow).state
        assertEquals(WatchNavMachine.Screen.MAC_DETAIL, s.screen)

        s = WatchNavMachine.step(s, WatchNavMachine.Event.TapRemove).state
        assertEquals(WatchNavMachine.Screen.CONFIRM_REMOVE, s.screen)

        s = WatchNavMachine.step(s, WatchNavMachine.Event.CancelRemove).state
        assertEquals(WatchNavMachine.Screen.MAC_DETAIL, s.screen)

        s = WatchNavMachine.step(s, WatchNavMachine.Event.TapRemove).state
        val confirmedRemove = WatchNavMachine.step(s, WatchNavMachine.Event.ConfirmRemove)
        s = confirmedRemove.state
        assertEquals(WatchNavMachine.Screen.HOME, s.screen)
        assertEquals(
            listOf(WatchNavMachine.Action.ForgetPairedMac, WatchNavMachine.Action.StartLinkService),
            confirmedRemove.actions,
        )

        val exitHome = WatchNavMachine.step(s, WatchNavMachine.Event.Back)
        assertEquals(listOf(WatchNavMachine.Action.ExitActivity), exitHome.actions)
    }

    @Test fun combinatorialProcessRecreateAndResumeRecovery() {
        // 1. User swipes away / wrist-drops mid-pairing while 6-digit code is live on PairingState:
        //    relaunching MainActivity resumes PAIRING without wiping PairingState!
        val relaunchMidPair = WatchNavMachine.step(
            WatchNavMachine.State(),
            WatchNavMachine.Event.Launch(
                actionPair = false,
                onboardingDone = true,
                nearbyGranted = true,
                activePairingFlow = true,
            ),
        )
        assertEquals(WatchNavMachine.Screen.PAIRING, relaunchMidPair.state.screen)
        assertEquals(listOf(WatchNavMachine.Action.StartLinkService), relaunchMidPair.actions)

        // 2. Activity was on HOME in background when pairing session opened, then resumed -> jumps to PAIRING.
        val resumeIntoActivePair = WatchNavMachine.step(
            WatchNavMachine.State(screen = WatchNavMachine.Screen.HOME),
            WatchNavMachine.Event.Resume(activePairingFlow = true, isPaired = false),
        )
        assertEquals(WatchNavMachine.Screen.PAIRING, resumeIntoActivePair.state.screen)

        // 3. Activity was on CONFIRM_REMOVE or MAC_DETAIL when Mac pairing was cleared -> returns to HOME.
        val resumeAfterUnpair = WatchNavMachine.step(
            WatchNavMachine.State(screen = WatchNavMachine.Screen.CONFIRM_REMOVE),
            WatchNavMachine.Event.Resume(activePairingFlow = false, isPaired = false),
        )
        assertEquals(WatchNavMachine.Screen.HOME, resumeAfterUnpair.state.screen)
    }

    // ---- WatchAdvertisingMachine (WATCH-8) ----------------------------------

    @Test fun advertisingObeysBatteryAndSingleCentralInvariants() {
        var s = WatchAdvertisingMachine.State.STOPPED

        // Unpaired and pairing window closed -> never advertise.
        val idle = WatchAdvertisingMachine.step(
            s,
            WatchAdvertisingMachine.Event.Evaluate(
                bleReady = true,
                connectedCount = 0,
                pairingWindowOpen = false,
                isPaired = false,
                gatesAllowed = true,
            ),
        )
        assertEquals(WatchAdvertisingMachine.State.STOPPED, idle.state)
        assertTrue(idle.actions.isEmpty())

        // Pairing window opens -> starts advertising even when unpaired.
        val pairOpen = WatchAdvertisingMachine.step(
            s,
            WatchAdvertisingMachine.Event.Evaluate(
                bleReady = true,
                connectedCount = 0,
                pairingWindowOpen = true,
                isPaired = false,
                gatesAllowed = false,
            ),
        )
        s = pairOpen.state
        assertEquals(WatchAdvertisingMachine.State.STARTING, s)
        assertEquals(listOf(WatchAdvertisingMachine.Action.StartAdvertising), pairOpen.actions)

        s = WatchAdvertisingMachine.step(s, WatchAdvertisingMachine.Event.StartSucceeded).state
        assertEquals(WatchAdvertisingMachine.State.ADVERTISING, s)

        // Central connects -> immediately stops advertising (battery + exclusivity).
        val connected = WatchAdvertisingMachine.step(
            s,
            WatchAdvertisingMachine.Event.Evaluate(
                bleReady = true,
                connectedCount = 1,
                pairingWindowOpen = true,
                isPaired = true,
                gatesAllowed = true,
            ),
        )
        s = connected.state
        assertEquals(WatchAdvertisingMachine.State.STOPPED, s)
        assertEquals(listOf(WatchAdvertisingMachine.Action.StopAdvertising), connected.actions)

        // Central disconnects while paired + gates allowed -> resumes advertising!
        val disconnectedReady = WatchAdvertisingMachine.step(
            s,
            WatchAdvertisingMachine.Event.Evaluate(
                bleReady = true,
                connectedCount = 0,
                pairingWindowOpen = false,
                isPaired = true,
                gatesAllowed = true,
            ),
        )
        s = disconnectedReady.state
        assertEquals(WatchAdvertisingMachine.State.STARTING, s)
        assertEquals(listOf(WatchAdvertisingMachine.Action.StartAdvertising), disconnectedReady.actions)

        // Watch locks / paused before StartSucceeded callback arrives -> stops immediately AND handles late callback!
        val gateClosedWhileStarting = WatchAdvertisingMachine.step(
            s,
            WatchAdvertisingMachine.Event.Evaluate(
                bleReady = true,
                connectedCount = 0,
                pairingWindowOpen = false,
                isPaired = true,
                gatesAllowed = false,
            ),
        )
        s = gateClosedWhileStarting.state
        assertEquals(WatchAdvertisingMachine.State.STOPPED, s)
        assertEquals(listOf(WatchAdvertisingMachine.Action.StopAdvertising), gateClosedWhileStarting.actions)

        val lateSuccess = WatchAdvertisingMachine.step(s, WatchAdvertisingMachine.Event.StartSucceeded)
        assertEquals(WatchAdvertisingMachine.State.STOPPED, lateSuccess.state)
        assertEquals(listOf(WatchAdvertisingMachine.Action.StopAdvertising), lateSuccess.actions)
    }
}
