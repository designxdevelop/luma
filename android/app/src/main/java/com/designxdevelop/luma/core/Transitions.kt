package com.designxdevelop.luma.core

import kotlin.math.roundToInt

// Sleep Fade and Sunrise Wake-Up: slow ramps sampled from elapsed time, so a tick that arrives
// late (or a ramp picked up mid-way) lands on the right value instead of replaying missed steps.

enum class TransitionKind(val title: String, val minutes: List<Int>) {
    SleepFade("Sleep Fade", listOf(5, 15, 30, 60)),
    SunriseWake("Sunrise Wake-Up", listOf(10, 15, 30)),
}

data class TransitionPlan(
    val kind: TransitionKind,
    val durationSeconds: Double,
    /** Where a sleep fade starts, or where a sunrise ends. */
    val brightness: Int = 80,
    /** The bright end's white: the light's own white for sleep, crisp daylight for sunrise. */
    val kelvin: Int = if (kind == TransitionKind.SunriseWake) 5600 else 4000,
    /** The light can show RGB, so the dim end glows ember red instead of stopping at its warmest white. */
    val color: Boolean = true,
)

/** One of [kelvin] and [rgb] is set. */
data class TransitionSample(val finished: Boolean, val brightness: Int, val kelvin: Int?, val rgb: Int?)

object TransitionEngine {
    /** 2000 K as a color, then down to embers. */
    val EMBERS = listOf(0xFF8A12, 0xFF5A0A, 0xFF3D0A)
    /** Deep ember red up to the first warm white. */
    val DAWN = listOf(0xFF1E00, 0xFF5A0A, 0xFF9329)
    private const val EMBER_SHARE = 0.3
    private const val DAWN_SHARE = 0.35

    fun progress(plan: TransitionPlan, elapsed: Double): Double {
        val t = if (elapsed.isNaN()) 0.0 else maxOf(0.0, elapsed)
        val duration = if (plan.durationSeconds.isFinite()) maxOf(0.0, plan.durationSeconds) else 1800.0
        return if (duration == 0.0) 1.0 else minOf(1.0, t / duration)
    }

    fun sample(plan: TransitionPlan, elapsed: Double): TransitionSample {
        val p = progress(plan, elapsed)
        val eased = p * p * (3 - 2 * p)
        val bright = plan.brightness.coerceIn(1, 100)
        val white = plan.kelvin.coerceIn(2000, 9000)
        fun kelvin(gain: Double) = ((2000 + (white - 2000) * gain) / 100).roundToInt() * 100
        return when (plan.kind) {
            TransitionKind.SleepFade -> {
                val gain = 1 - eased
                val level = 1 + ((bright - 1) * gain).roundToInt()
                if (plan.color && p >= 1 - EMBER_SHARE) TransitionSample(p >= 1, level, null, SpatialGradient.sample(EMBERS, (p - (1 - EMBER_SHARE)) / EMBER_SHARE))
                // White lights spend the whole fade getting warmer; color lights reach 2000 K as the embers begin.
                else TransitionSample(p >= 1, level, kelvin(if (plan.color) 1 - smooth(p / (1 - EMBER_SHARE)) else gain), null)
            }
            TransitionKind.SunriseWake -> {
                val level = 1 + ((bright - 1) * eased).roundToInt()
                if (plan.color && p < DAWN_SHARE) TransitionSample(false, level, null, SpatialGradient.sample(DAWN, p / DAWN_SHARE))
                else TransitionSample(p >= 1, level, kelvin(if (plan.color) smooth((p - DAWN_SHARE) / (1 - DAWN_SHARE)) else eased), null)
            }
        }
    }

    private fun smooth(t: Double): Double { val c = t.coerceIn(0.0, 1.0); return c * c * (3 - 2 * c) }

    /**
     * What to send at [elapsed] seconds, given the last time something was sent ([previousElapsed], null at the start).
     * Unchanged values are left out. A sunrise turns the light on first; a sleep fade turns it off once, at the end.
     */
    fun commands(plan: TransitionPlan, elapsed: Double, previousElapsed: Double? = null): List<CapabilityCommand> {
        val now = sample(plan, elapsed)
        val before = previousElapsed?.let { sample(plan, it) }
        if (plan.kind == TransitionKind.SleepFade && now.finished) return if (before?.finished == true) emptyList() else listOf(CapabilityCommand.power(false))
        return buildList {
            if (plan.kind == TransitionKind.SunriseWake && before == null) add(CapabilityCommand.power(true))
            if (before?.brightness != now.brightness) add(CapabilityCommand.brightness(now.brightness))
            if (now.rgb != null && before?.rgb != now.rgb) add(CapabilityCommand.rgb(now.rgb))
            if (now.kelvin != null && before?.kelvin != now.kelvin) add(CapabilityCommand.kelvin(now.kelvin))
        }
    }

    fun remainingSeconds(plan: TransitionPlan, elapsed: Double): Int = (plan.durationSeconds * (1 - progress(plan, elapsed))).roundToInt()

    /** `14:05`, or `1:02:30` past an hour. */
    fun countdown(seconds: Int): String {
        val s = maxOf(0, seconds)
        return if (s >= 3600) "%d:%02d:%02d".format(s / 3600, s % 3600 / 60, s % 60) else "%d:%02d".format(s / 60, s % 60)
    }

    /** Seconds between sends: about 120 steps a ramp, never faster than every 2 s (a cloud-only light takes one command a second). */
    fun tickSeconds(plan: TransitionPlan): Double = (plan.durationSeconds / 120).coerceIn(2.0, 30.0)
}
