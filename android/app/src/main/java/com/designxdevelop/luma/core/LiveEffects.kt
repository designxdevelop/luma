package com.designxdevelop.luma.core

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.roundToInt
import kotlin.math.sin

// Live effects Luma animates itself, frame by frame, over LAN. The engine is a pure function of
// (settings, seconds since start, position): no timers, no stored state, no randomness, so a frame
// can be replayed, tested, and shown in the demo home exactly as a real light would get it.

enum class LiveEffectPreset(val title: String, val palette: List<Int>) {
    Aurora("Aurora", listOf(0x00E5A0, 0x3FA9F5, 0x8A5CF6)),
    Fireplace("Fireplace", listOf(0xFF2A00, 0xFF5A0A, 0xFF8A1F, 0xFFC46B)),
    Ocean("Ocean", listOf(0x0047AB, 0x0077FF, 0x00C6D7, 0x6FE3E1)),
    Synthwave("Synthwave", listOf(0xFF2A6D, 0xD300C5, 0x7A04EB, 0x05D9E8)),
    Candlelight("Candlelight", listOf(0xFF7A1F, 0xFF9A3C, 0xFFB56B)),
    PrismaticWave("Prismatic Wave", listOf(0xFF3B30, 0xFFD60A, 0x34C759, 0x0A84FF, 0xAF52DE)),
    FocusBreathe("Focus Breathe", listOf(0xFFE9C4, 0xEAF2FF)),
    Thunderstorm("Thunderstorm", listOf(0x101C4A, 0x1F2F7A, 0x3A2A7A)),
    CustomPalette("Custom Palette", listOf(0xFF5E62, 0xFF9966, 0xB24592));

    companion object {
        /** The preset whose name starts with [text] ("aurora", "prismatic", "focus"), ignoring case and spaces. */
        fun named(text: String): LiveEffectPreset? {
            val q = text.lowercase().filter { it.isLetterOrDigit() }
            return if (q.length < 3) null else entries.firstOrNull { it.title.lowercase().filter(Char::isLetterOrDigit).startsWith(q) }
        }
    }
}

enum class SpatialMode(val title: String, val detail: String) {
    Synchronized("Synchronized", "Every light shows the same moment."),
    Wave("Wave", "The effect travels from light to light."),
    Mirror("Mirror", "It spreads out from the middle light."),
    FloorPlanSweep("Floor Plan Sweep", "It crosses the room in floor-plan order, left to right."),
}

data class LiveEffectConfig(
    val preset: LiveEffectPreset = LiveEffectPreset.Aurora,
    val mode: SpatialMode = SpatialMode.Wave,
    /** 1 is the preset's own pace. */
    val speed: Double = 1.0,
    /** How deep the movement goes: 0 is nearly still, 1 swings from dim to full. */
    val intensity: Double = 0.7,
    val brightnessCap: Int = 80,
    val customPalette: List<Int> = emptyList(),
) {
    fun clamped() = copy(
        speed = if (speed.isFinite()) speed.coerceIn(0.1, 4.0) else 1.0,
        intensity = if (intensity.isFinite()) intensity.coerceIn(0.0, 1.0) else 0.7,
        brightnessCap = brightnessCap.coerceIn(1, 100),
        customPalette = customPalette.filter { it in 0..0xFFFFFF }.take(8),
    )
}

/** A light in an effect: where it sits along the effect (0…1) and how many LEDs it shows separately (0 for one color). */
data class EffectLight(val id: String, val position: Double, val ledCount: Int = 0)

/** [rgb] and [brightness] for a one-color light (`colorwc` + `brightness`); [leds] for a per-LED strip, brightness baked in. */
data class EffectFrame(val rgb: Int, val brightness: Int, val leds: List<Int>)

object LiveEffectEngine {
    /**
     * Positions for the chosen lights. Floor Plan Sweep orders them by pin, left to right, stretched
     * to the full width; lights with no pin follow in list order. The other modes use list order.
     */
    fun layout(ids: List<String>, mode: SpatialMode, pinX: Map<String, Double> = emptyMap(), ledCounts: Map<String, Int> = emptyMap()): List<EffectLight> {
        val n = ids.size
        if (n == 0) return emptyList()
        val placed = if (mode == SpatialMode.FloorPlanSweep) ids.filter { pinX[it]?.isFinite() == true } else emptyList()
        val lo = placed.minOfOrNull { pinX.getValue(it) } ?: 0.0
        val span = (placed.maxOfOrNull { pinX.getValue(it) } ?: 0.0) - lo
        return ids.mapIndexed { i, id ->
            val position = if (id in placed && span > 1e-6) (pinX.getValue(id) - lo) / span else (i + 0.5) / n
            EffectLight(id, position, (ledCounts[id] ?: 0).coerceIn(0, 100))
        }
    }

    /** One frame for every light, [elapsed] seconds after the effect started. */
    fun frame(config: LiveEffectConfig, elapsed: Double, lights: List<EffectLight>): Map<String, EffectFrame> {
        val c = config.clamped()
        val n = maxOf(1, lights.size)
        fun place(raw: Double) = when (c.mode) {
            SpatialMode.Synchronized -> 0.0
            SpatialMode.Mirror -> abs(raw * 2 - 1)
            SpatialMode.Wave, SpatialMode.FloorPlanSweep -> raw
        }
        return lights.associate { light ->
            val center = sample(c, elapsed, place(light.position))
            val m = light.ledCount.coerceIn(0, 100)
            // A strip covers its own slice of the effect, so a wave runs along it and on to the next light.
            val leds = List(m) { j ->
                val t = sample(c, elapsed, place(light.position + ((j + 0.5) / m - 0.5) / n))
                SpatialGradient.scaled(t.rgb, t.brightness / 100.0)
            }
            light.id to EffectFrame(center.rgb, center.brightness, leds)
        }
    }

    /** The effect at one point: [x] is the position along it. */
    fun sample(config: LiveEffectConfig, elapsed: Double, x: Double): LightTarget {
        val c = config.clamped()
        val s = (if (elapsed.isFinite()) maxOf(0.0, elapsed) else 0.0) * c.speed
        val k = c.intensity
        fun cycle(period: Double, spread: Double = 1.0) = (1 - cos(2 * PI * frac(s / period + x * spread))) / 2
        var rgb: Int
        var gain: Double
        when (c.preset) {
            LiveEffectPreset.Aurora -> { rgb = SpatialGradient.sample(c.preset.palette, cycle(12.0, 0.8)); gain = dip(k * 0.5, noise(s * 0.6 + x * 5)) }
            LiveEffectPreset.Ocean -> { rgb = SpatialGradient.sample(c.preset.palette, cycle(9.0)); gain = dip(k * 0.6, (1 + sin(2 * PI * (s / 4 + x * 2))) / 2) }
            LiveEffectPreset.Synthwave -> { rgb = SpatialGradient.sample(c.preset.palette, cycle(5.0)); gain = dip(k * 0.35, (1 + cos(2 * PI * frac(s / 1.2 + x))) / 2) }
            LiveEffectPreset.Fireplace -> {
                val flicker = 0.6 * noise(s * 7 + x * 31) + 0.4 * noise(s * 2.3 + x * 7)
                rgb = SpatialGradient.sample(c.preset.palette, flicker); gain = dip(k * 0.7, flicker)
            }
            LiveEffectPreset.Candlelight -> {
                val flicker = noise(s * 4 + x * 13)
                rgb = SpatialGradient.sample(c.preset.palette, 0.3 + 0.4 * flicker); gain = dip(k * 0.35, flicker)
            }
            LiveEffectPreset.PrismaticWave -> { rgb = AudioReactive.hueToRGB(s * 30 + x * 360); gain = dip(k * 0.2, cycle(6.0)) }
            LiveEffectPreset.FocusBreathe -> { val breath = cycle(8.0, 0.25); rgb = SpatialGradient.sample(c.preset.palette, breath); gain = dip(k * 0.8, breath) }
            LiveEffectPreset.Thunderstorm -> {
                rgb = SpatialGradient.sample(c.preset.palette, noise(s * 0.3 + x * 3))
                gain = 0.25 + 0.15 * noise(s * 0.8 + x * 5)
                // One possible strike per 1.4 s window; it reaches lights further along a moment later.
                val window = floor(s / STRIKE_WINDOW).toLong()
                for (w in window - 1..window) {
                    if (w < 0 || hash(w * 2) >= 0.15 + 0.45 * k) continue
                    val since = s - (w * STRIKE_WINDOW + hash(w * 2 + 1) * 0.9) - x * 0.12
                    if (since < 0 || since > 0.6) continue
                    val flash = exp(-since * 9)
                    rgb = mix(rgb, 0xE8F0FF, flash); gain += (1 - gain) * flash
                }
            }
            LiveEffectPreset.CustomPalette -> {
                val palette = c.customPalette.ifEmpty { c.preset.palette }
                // Closed loop: the last color runs back into the first.
                rgb = SpatialGradient.sample(palette + palette.first(), frac(s / 10 + x)); gain = dip(k * 0.3, cycle(7.0))
            }
        }
        return LightTarget(rgb, maxOf(1, (c.brightnessCap * gain).roundToInt()))
    }

    private const val STRIKE_WINDOW = 1.4

    /** Full at [level] 1, down by [depth] at 0. */
    private fun dip(depth: Double, level: Double) = 1 - depth * (1 - AudioReactive.clamp01(level))
    private fun frac(v: Double) = v - floor(v)

    private fun mix(a: Int, b: Int, t: Double): Int {
        fun channel(shift: Int) = (((a shr shift) and 255) + (((b shr shift) and 255) - ((a shr shift) and 255)) * t).roundToInt()
        return (channel(16) shl 16) or (channel(8) shl 8) or channel(0)
    }

    /** A fixed pseudo-random value in 0…1 for each integer: the same everywhere, every run. */
    internal fun hash(i: Long): Double {
        var h = (i xor 0x5DEECE66DL) * 0x2545F4914F6CDD1DL
        h = h xor (h ushr 29)
        h *= -0x40A7B892E31B1A47L
        h = h xor (h ushr 32)
        return (h ushr 11).toDouble() / (1L shl 53).toDouble()
    }

    /** Smooth 1-D value noise in 0…1: flicker that never jumps. */
    internal fun noise(v: Double): Double {
        val i = floor(v)
        val f = v - i
        val u = f * f * (3 - 2 * f)
        return hash(i.toLong()) * (1 - u) + hash(i.toLong() + 1) * u
    }
}
