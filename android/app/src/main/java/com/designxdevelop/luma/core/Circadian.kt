package com.designxdevelop.luma.core

import kotlinx.serialization.Serializable
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.tan

// Adaptive daylight: white temperature (and optionally brightness) that follows the sun through
// the day. Pure math: the app supplies the clock and decides which lights to send to.

enum class CircadianCurve(val title: String, val detail: String) {
    Natural("Natural", "Warm at dawn, daylight at noon, embers at night."),
    WarmFocus("Warm Focus", "Never cooler than 4500 K: bright enough to work, easy on the eyes."),
    EarlyBird("Early Bird", "The whole day runs 90 minutes early and winds down sooner."),
    NightOwl("Night Owl", "Daylight holds two hours later into the evening."),
    Custom("Custom", "Your own points."),
}

@Serializable
data class CircadianPoint(val minute: Int, val kelvin: Int, val brightness: Int)

@Serializable
data class CircadianSettings(
    val enabled: Boolean = false,
    val curve: CircadianCurve = CircadianCurve.Natural,
    /** Off by default: most people set brightness themselves. */
    val adjustBrightness: Boolean = false,
    val rooms: List<String> = emptyList(),
    val custom: List<CircadianPoint> = DEFAULT_CUSTOM,
    /** Sets day length through the year. No location is read: this is the person's own number. */
    val latitude: Double = 40.0,
) {
    companion object {
        val DEFAULT_CUSTOM = listOf(CircadianPoint(6 * 60, 2400, 30), CircadianPoint(9 * 60, 4500, 90), CircadianPoint(13 * 60, 5500, 100),
            CircadianPoint(19 * 60, 3200, 70), CircadianPoint(22 * 60, 2200, 25))
    }
}

data class CircadianTarget(val kelvin: Int, val brightness: Int)

object CircadianEngine {
    const val DAY = 1440

    /**
     * Sunrise and sunset in minutes after local midnight, from the sunrise equation.
     * ponytail: solar noon is taken as 12:00 clock time plus [clockOffsetMinutes] (60 during daylight
     * saving), which ignores where you sit in your time zone (± 30 minutes or so). Add longitude if that matters.
     */
    fun solarTimes(dayOfYear: Int, latitude: Double, clockOffsetMinutes: Int = 0): Pair<Int, Int> {
        val lat = (if (latitude.isFinite()) latitude else 40.0).coerceIn(-65.0, 65.0) * PI / 180
        val declination = 23.44 * PI / 180 * sin(2 * PI * (284 + dayOfYear) / 365.0)
        val halfDay = acos((-tan(lat) * tan(declination)).coerceIn(-1.0, 1.0)) * 180 / PI * 4 // minutes
        val noon = 720 + clockOffsetMinutes
        return (noon - halfDay).roundToInt().coerceIn(0, DAY - 1) to (noon + halfDay).roundToInt().coerceIn(0, DAY - 1)
    }

    /** The curve's key points for a day with this sunrise and sunset, sorted by minute. */
    fun points(settings: CircadianSettings, sunrise: Int, sunset: Int): List<CircadianPoint> {
        val noon = (sunrise + sunset) / 2
        fun p(minute: Int, kelvin: Int, brightness: Int) = CircadianPoint(Math.floorMod(minute, DAY), kelvin, brightness)
        fun natural(rise: Int, set: Int, mid: Int) = listOf(p(rise - 60, 2200, 20), p(rise, 2700, 45), p(rise + 120, 4500, 85), p(mid, 6000, 100),
            p(set - 90, 4300, 90), p(set, 3000, 70), p(set + 120, 2400, 40), p(set + 240, 2200, 20))
        val raw = when (settings.curve) {
            CircadianCurve.Natural -> natural(sunrise, sunset, noon)
            CircadianCurve.WarmFocus -> listOf(p(sunrise - 30, 2300, 30), p(sunrise, 2700, 50), p(sunrise + 90, 3800, 90), p(noon, 4500, 100),
                p(sunset - 60, 3800, 90), p(sunset, 2900, 65), p(sunset + 150, 2300, 30))
            CircadianCurve.EarlyBird -> natural(sunrise - 90, sunset - 60, noon - 90)
            CircadianCurve.NightOwl -> natural(sunrise + 60, sunset + 120, noon + 90)
            CircadianCurve.Custom -> settings.custom.map { p(it.minute, it.kelvin, it.brightness) }
        }
        return raw.map { it.copy(kelvin = it.kelvin.coerceIn(2000, 9000), brightness = it.brightness.coerceIn(1, 100)) }
            .distinctBy { it.minute }.sortedBy { it.minute }
    }

    /** White temperature (to the nearest 50 K) and brightness at [minuteOfDay], interpolated around midnight. */
    fun target(settings: CircadianSettings, minuteOfDay: Double, sunrise: Int, sunset: Int): CircadianTarget {
        val pts = points(settings, sunrise, sunset)
        if (pts.isEmpty()) return CircadianTarget(4000, 80)
        if (pts.size == 1) return CircadianTarget(pts[0].kelvin, pts[0].brightness)
        val m = ((if (minuteOfDay.isFinite()) minuteOfDay else 0.0) % DAY + DAY) % DAY
        val next = pts.indexOfFirst { it.minute > m }.let { if (it < 0) 0 else it }
        val a = pts[Math.floorMod(next - 1, pts.size)]
        val b = pts[next]
        val span = Math.floorMod(b.minute - a.minute, DAY).toDouble()
        val t = if (span == 0.0) 0.0 else ((m - a.minute + DAY) % DAY) / span
        // Smoothstep between points: no visible corner as the day passes one.
        val e = t * t * (3 - 2 * t)
        val kelvin = a.kelvin + (b.kelvin - a.kelvin) * e
        return CircadianTarget((kelvin / 50).roundToInt() * 50, (a.brightness + (b.brightness - a.brightness) * e).roundToInt().coerceIn(1, 100))
    }

    /** The whole day at even steps, for the preview. */
    fun curve(settings: CircadianSettings, sunrise: Int, sunset: Int, samples: Int = 96): List<CircadianTarget> =
        List(maxOf(2, samples)) { target(settings, it * DAY.toDouble() / maxOf(2, samples), sunrise, sunset) }

    /** The sun's height for the preview marker: 0 at the horizon, 1 at noon, negative at night. */
    fun sunHeight(minuteOfDay: Double, sunrise: Int, sunset: Int): Double {
        val length = (sunset - sunrise).toDouble()
        if (length <= 0) return -1.0
        val m = (minuteOfDay % DAY + DAY) % DAY
        if (m in sunrise.toDouble()..sunset.toDouble()) return sin(PI * (m - sunrise) / length)
        val night = DAY - length
        val into = if (m > sunset) m - sunset else m + DAY - sunset
        return -sin(PI * into / night)
    }

    /** Worth sending: 100 K or 3 % since the last send. Keeps a slow drift from becoming a stream of commands. */
    fun differs(sent: CircadianTarget?, next: CircadianTarget, adjustBrightness: Boolean): Boolean =
        sent == null || abs(sent.kelvin - next.kelvin) >= 100 || (adjustBrightness && abs(sent.brightness - next.brightness) >= 3)

    /** Whether a manual change hands this light back to the person (paused) or back to the curve. */
    fun pausesOn(command: CapabilityCommand): Boolean? = when (command.instance) {
        // Off, or back on: the next time it's on, it follows the curve again.
        "powerSwitch" -> false
        "brightness", "colorRgb", "colorTemperatureK", "lightScene", "diyScene", "snapshot", "segmentedColorRgb", "segmentedBrightness" -> true
        else -> null
    }
}
