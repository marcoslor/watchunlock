package io.github.marcoslor.watchunlock

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Tests [WatchStatus] priority order and exact copy across every state in
 * WATCH-1, WATCH-4, WATCH-10 and CONV-WU-02.
 */
class WatchStatusTest {
    private fun base() = WatchStatus.Input(
        nearbyPermissionGranted = true,
        hasScreenLock = true,
        pairedMacName = "MacBook Pro",
        paused = false,
        onBody = true,
        keyguardLocked = false,
        bedtimeMode = false,
        theaterMode = false,
        batterySaver = false,
    )

    @Test fun readyStateShowsMacName() {
        val d = WatchStatus.resolve(base())
        assertEquals("Ready to unlock MacBook Pro", d.text)
        assertTrue(d.isReady)
    }

    @Test fun nearbyPermissionDeniedTakesTopPriority() {
        val d = WatchStatus.resolve(base().copy(nearbyPermissionGranted = false, hasScreenLock = false, pairedMacName = null))
        assertEquals("WatchUnlock needs Nearby devices to talk to your Mac", d.text)
        assertTrue(d.needsNearbyPermission)
        assertFalse(d.isReady)
    }

    @Test fun noScreenLockBeatsNotPairedAndGates() {
        val d = WatchStatus.resolve(base().copy(hasScreenLock = false, pairedMacName = null))
        assertEquals("Set a screen lock to use WatchUnlock", d.text)
        assertTrue(d.needsScreenLock)
        assertFalse(d.isReady)
    }

    @Test fun blockingPriorityOrderMatchesWatch1() {
        assertEquals("Not paired with a Mac", WatchStatus.resolve(base().copy(pairedMacName = null, paused = true)).text)
        assertEquals("Paused", WatchStatus.resolve(base().copy(paused = true, onBody = false)).text)
        assertEquals("Put your watch on", WatchStatus.resolve(base().copy(onBody = false, keyguardLocked = true)).text)
        assertEquals("Unlock your watch first", WatchStatus.resolve(base().copy(keyguardLocked = true, bedtimeMode = true)).text)
        assertEquals("Off during Bedtime mode", WatchStatus.resolve(base().copy(bedtimeMode = true, theaterMode = true)).text)
        assertEquals("Off during theater mode", WatchStatus.resolve(base().copy(theaterMode = true, batterySaver = true)).text)
        assertEquals("Off in power saving mode", WatchStatus.resolve(base().copy(batterySaver = true)).text)
    }
}
