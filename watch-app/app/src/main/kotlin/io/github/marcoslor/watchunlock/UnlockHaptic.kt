package io.github.marcoslor.watchunlock

import android.content.Context
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager

/**
 * The watch's unlock haptic (DESIGN.md §2, WATCH-5, UNLOCK-15).
 *
 * Implements the three candidates from DESIGN.md §2 with Composition
 * primitives where supported and the exact waveform fallback otherwise.
 * The default is B, the latch: it feels like a lock opening and is unlike any
 * system or UI haptic (WATCH-5).
 */
object UnlockHaptic {
    enum class Candidate {
        /** A "da-DUM": a light beat, then a firm one (TICK 0.5, CLICK 1.0 after 70 ms). */
        A_DA_DUM,
        /** B "rise and click": a swell ending in a click (QUICK_RISE 0.6, CLICK 1.0 after 30 ms). */
        B_RISE_AND_CLICK,
        /** C "double knock": two equal knocks (THUD 0.8, THUD 0.8 after 110 ms). */
        C_DOUBLE_KNOCK,
    }

    val defaultCandidate: Candidate = Candidate.B_RISE_AND_CLICK

    data class WaveformSpec(val timings: LongArray, val amplitudes: IntArray)
    data class PrimitiveStep(val primitiveId: Int, val scale: Float, val delayMs: Int)

    fun primitiveSteps(candidate: Candidate): List<PrimitiveStep> = when (candidate) {
        Candidate.A_DA_DUM -> listOf(
            PrimitiveStep(VibrationEffect.Composition.PRIMITIVE_TICK, 0.5f, 0),
            PrimitiveStep(VibrationEffect.Composition.PRIMITIVE_CLICK, 1.0f, 70),
        )
        Candidate.B_RISE_AND_CLICK -> listOf(
            PrimitiveStep(VibrationEffect.Composition.PRIMITIVE_QUICK_RISE, 0.6f, 0),
            PrimitiveStep(VibrationEffect.Composition.PRIMITIVE_CLICK, 1.0f, 30),
        )
        Candidate.C_DOUBLE_KNOCK -> listOf(
            PrimitiveStep(VibrationEffect.Composition.PRIMITIVE_THUD, 0.8f, 0),
            PrimitiveStep(VibrationEffect.Composition.PRIMITIVE_THUD, 0.8f, 110),
        )
    }

    fun waveformSpec(candidate: Candidate): WaveformSpec = when (candidate) {
        Candidate.A_DA_DUM -> WaveformSpec(
            timings = longArrayOf(0, 20, 70, 40),
            amplitudes = intArrayOf(0, 90, 0, 255),
        )
        Candidate.B_RISE_AND_CLICK -> WaveformSpec(
            timings = longArrayOf(0, 40, 40, 40, 30, 40),
            amplitudes = intArrayOf(0, 60, 120, 200, 0, 255),
        )
        Candidate.C_DOUBLE_KNOCK -> WaveformSpec(
            timings = longArrayOf(0, 30, 110, 30),
            amplitudes = intArrayOf(0, 200, 0, 200),
        )
    }

    fun buildEffect(vibrator: Vibrator, candidate: Candidate = defaultCandidate): VibrationEffect {
        val steps = primitiveSteps(candidate)
        val ids = steps.map { it.primitiveId }.toIntArray()
        if (vibrator.areAllPrimitivesSupported(*ids)) {
            val comp = VibrationEffect.startComposition()
            for (step in steps) {
                comp.addPrimitive(step.primitiveId, step.scale, step.delayMs)
            }
            return comp.compose()
        }
        val wf = waveformSpec(candidate)
        return VibrationEffect.createWaveform(wf.timings, wf.amplitudes, -1)
    }

    fun play(context: Context, candidate: Candidate = defaultCandidate) {
        val vm = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager ?: return
        val vibrator = vm.defaultVibrator
        if (!vibrator.hasVibrator()) return
        vibrator.vibrate(buildEffect(vibrator, candidate))
    }
}
