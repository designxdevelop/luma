package com.designxdevelop.luma.core

import kotlin.math.hypot
import kotlin.math.roundToInt
import kotlin.math.sqrt

enum class GradientDirection(val title: String) { Horizontal("Left to right"), Vertical("Top to bottom"), Diagonal("Diagonal"), Radial("From the center") }

/** Curated looks, shared by the floor-plan painter and the strip painter. The first four match SpatialGradient.swift and ScenePalette. */
enum class GradientPreset(val title: String, val colors: List<Int>) {
    Sunset("Sunset", listOf(0xFF5E62, 0xFF9966, 0xB24592)),
    Cyberpunk("Cyberpunk", listOf(0xFF2A6D, 0xD300C5, 0x05D9E8)),
    Ocean("Ocean", listOf(0x0077FF, 0x00C6D7, 0x6FE3E1)),
    Aurora("Aurora", listOf(0x00E5A0, 0x3FA9F5, 0x8A5CF6)),
    Forest("Forest", listOf(0x0B6E4F, 0x1FA34A, 0x9BE15D)),
}

/** Gradients across floor-plan pins and along strips (port of SpatialGradient.swift, plus the strip helpers). */
object SpatialGradient {
    /** Evenly spaced stops, interpolated in linear light. An empty palette is black. */
    fun sample(colors: List<Int>, fraction: Double): Int {
        if (colors.isEmpty()) return 0
        val position = AudioReactive.clamp01(fraction) * (colors.size - 1)
        val index = position.toInt()
        val t = position - index
        val a = colors[index]
        val b = colors[minOf(index + 1, colors.size - 1)]
        fun channel(shift: Int): Int {
            val start = ScreenColorMath.linear((a shr shift) and 255)
            val end = ScreenColorMath.linear((b shr shift) and 255)
            return ScreenColorMath.srgb(start + (end - start) * t).roundToInt()
        }
        return (channel(16) shl 16) or (channel(8) shl 8) or channel(0)
    }

    /** The color dimmed toward black: how per-LED frames carry brightness. */
    fun scaled(rgb: Int, intensity: Double): Int {
        val gain = AudioReactive.clamp01(intensity)
        fun channel(shift: Int) = (((rgb shr shift) and 255) * gain).roundToInt()
        return (channel(16) shl 16) or (channel(8) shl 8) or channel(0)
    }

    /** Where a point sits along the gradient, 0…1. Radial starts at the center of the plan. */
    fun fraction(direction: GradientDirection, x: Double, y: Double): Double {
        val cx = AudioReactive.clamp01(x)
        val cy = AudioReactive.clamp01(y)
        return when (direction) {
            GradientDirection.Horizontal -> cx
            GradientDirection.Vertical -> cy
            GradientDirection.Diagonal -> (cx + cy) / 2
            GradientDirection.Radial -> hypot(cx - 0.5, cy - 0.5) * sqrt(2.0)
        }
    }

    /**
     * One color per placed light. The palette is stretched across the lights that are placed, so the
     * two furthest apart get its two ends however close together the pins are.
     */
    fun paint(pins: List<FloorPlanPin>, colors: List<Int>, direction: GradientDirection, reverse: Boolean = false): Map<String, Int> {
        val at = pins.associate { it.deviceID to fraction(direction, it.x, it.y) }
        val lo = at.values.minOrNull() ?: return emptyMap()
        val span = at.values.max() - lo
        return at.mapValues { (_, f) ->
            val t = if (span > 1e-6) (f - lo) / span else 0.5
            sample(colors, if (reverse) 1 - t else t)
        }
    }

    /** [count] colors along a strip, end to end. */
    fun strip(colors: List<Int>, count: Int): List<Int> = List(maxOf(0, count)) { sample(colors, if (count == 1) 0.5 else it.toDouble() / (count - 1)) }

    /** The first half, repeated back to front over the second. */
    fun <T> mirror(values: List<T>): List<T> = List(values.size) { values[minOf(it, values.size - 1 - it)] }

    /** Rotates along the strip: positive moves colors toward the end, wrapping. */
    fun <T> shift(values: List<T>, by: Int): List<T> = if (values.isEmpty()) values else List(values.size) { values[Math.floorMod(it - by, values.size)] }

    /** Radius of a lit pin's glow pool, in pin widths: dim lights pool tightly, bright ones spread. */
    fun glowRadius(brightness: Int?): Double = 0.9 + 1.6 * ((brightness ?: 60).coerceIn(1, 100) / 100.0)
}
