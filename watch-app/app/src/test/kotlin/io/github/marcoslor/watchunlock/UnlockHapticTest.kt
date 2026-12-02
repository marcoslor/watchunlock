package io.github.marcoslor.watchunlock

import android.os.VibrationEffect
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Verifies the three unlock haptic candidates match docs/DESIGN.md §2 (WATCH-5).
 */
class UnlockHapticTest {
    @Test fun primitiveSpecsMatchDesignDoc() {
        val a = UnlockHaptic.primitiveSteps(UnlockHaptic.Candidate.A_DA_DUM)
        assertEquals(2, a.size)
        assertEquals(VibrationEffect.Composition.PRIMITIVE_TICK, a[0].primitiveId)
        assertEquals(0.5f, a[0].scale)
        assertEquals(70, a[1].delayMs)
        assertEquals(VibrationEffect.Composition.PRIMITIVE_CLICK, a[1].primitiveId)
        assertEquals(1.0f, a[1].scale)

        val b = UnlockHaptic.primitiveSteps(UnlockHaptic.Candidate.B_RISE_AND_CLICK)
        assertEquals(VibrationEffect.Composition.PRIMITIVE_QUICK_RISE, b[0].primitiveId)
        assertEquals(0.6f, b[0].scale)
        assertEquals(30, b[1].delayMs)
        assertEquals(VibrationEffect.Composition.PRIMITIVE_CLICK, b[1].primitiveId)

        val c = UnlockHaptic.primitiveSteps(UnlockHaptic.Candidate.C_DOUBLE_KNOCK)
        assertEquals(VibrationEffect.Composition.PRIMITIVE_THUD, c[0].primitiveId)
        assertEquals(0.8f, c[0].scale)
        assertEquals(110, c[1].delayMs)
        assertEquals(VibrationEffect.Composition.PRIMITIVE_THUD, c[1].primitiveId)
    }

    @Test fun waveformFallbacksMatchDesignDoc() {
        val a = UnlockHaptic.waveformSpec(UnlockHaptic.Candidate.A_DA_DUM)
        assertArrayEquals(longArrayOf(0, 20, 70, 40), a.timings)
        assertArrayEquals(intArrayOf(0, 90, 0, 255), a.amplitudes)

        val c = UnlockHaptic.waveformSpec(UnlockHaptic.Candidate.C_DOUBLE_KNOCK)
        assertArrayEquals(longArrayOf(0, 30, 110, 30), c.timings)
        assertArrayEquals(intArrayOf(0, 200, 0, 200), c.amplitudes)
    }

    /** WATCH-5: the unlock haptic feels like a lock opening, a swell that ends in a latch click. */
    @Test fun defaultIsTheLatch() {
        assertEquals(UnlockHaptic.Candidate.B_RISE_AND_CLICK, UnlockHaptic.defaultCandidate)
        val b = UnlockHaptic.waveformSpec(UnlockHaptic.defaultCandidate)
        assertEquals(255, b.amplitudes.last())
    }
}
