package com.designxdevelop.luma.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

/** The pure engines behind live effects, adaptive daylight, sleep/sunrise ramps, quick commands and gradients. */
class EnginesTest {
    // ---- Gradients ----

    @Test fun gradients() {
        val redBlue = listOf(0xFF0000, 0x0000FF)
        assertEquals(0xFF0000, SpatialGradient.sample(redBlue, 0.0)); assertEquals(0x0000FF, SpatialGradient.sample(redBlue, 1.0))
        assertEquals(0xFF0000, SpatialGradient.sample(redBlue, -3.0)); assertEquals(0x0000FF, SpatialGradient.sample(redBlue, 7.0))
        val mid = SpatialGradient.sample(redBlue, 0.5)
        // Mixed in linear light: the midpoint is brighter than the sRGB average (0x80), and even.
        assertEquals(mid shr 16 and 255, mid and 255); assertTrue((mid and 255) > 0x80)
        assertEquals(0x808080, SpatialGradient.scaled(0xFFFFFF, 0.5)); assertEquals(0, SpatialGradient.scaled(0xFFFFFF, -1.0)); assertEquals(0x123456, SpatialGradient.scaled(0x123456, 9.0))

        assertEquals(listOf(0xFF0000, mid, 0x0000FF), SpatialGradient.strip(redBlue, 3))
        assertEquals(listOf(mid), SpatialGradient.strip(redBlue, 1)); assertTrue(SpatialGradient.strip(redBlue, 0).isEmpty())
        assertEquals(listOf(1, 2, 3, 2, 1), SpatialGradient.mirror(listOf(1, 2, 3, 4, 5))); assertEquals(listOf(1, 2, 2, 1), SpatialGradient.mirror(listOf(1, 2, 3, 4)))
        assertEquals(listOf(3, 1, 2), SpatialGradient.shift(listOf(1, 2, 3), 1)); assertEquals(listOf(2, 3, 1), SpatialGradient.shift(listOf(1, 2, 3), -1))
        assertEquals(listOf(1, 2, 3), SpatialGradient.shift(listOf(1, 2, 3), 3)); assertTrue(SpatialGradient.shift(emptyList<Int>(), 2).isEmpty())
        assertEquals(listOf(1, null, null, 1), SpatialGradient.mirror(listOf(1, null, 3, 4)))

        // The palette stretches across the lights that are placed, however close together they sit.
        val pins = listOf(FloorPlanPin("a", 0.2, 0.9), FloorPlanPin("b", 0.4, 0.1), FloorPlanPin("c", 0.3, 0.5))
        assertEquals(mapOf("a" to 0xFF0000, "b" to 0x0000FF, "c" to mid), SpatialGradient.paint(pins, redBlue, GradientDirection.Horizontal))
        assertEquals(mapOf("a" to 0x0000FF, "b" to 0xFF0000, "c" to mid), SpatialGradient.paint(pins, redBlue, GradientDirection.Horizontal, reverse = true))
        assertEquals(mapOf("a" to 0x0000FF, "b" to 0xFF0000, "c" to mid), SpatialGradient.paint(pins, redBlue, GradientDirection.Vertical))
        assertEquals(mapOf("a" to mid), SpatialGradient.paint(pins.take(1), redBlue, GradientDirection.Diagonal))
        assertTrue(SpatialGradient.paint(emptyList(), redBlue, GradientDirection.Radial).isEmpty())
        assertEquals(0.0, SpatialGradient.fraction(GradientDirection.Radial, 0.5, 0.5), 1e-9); assertEquals(1.0, SpatialGradient.fraction(GradientDirection.Radial, 1.0, 0.0), 1e-9)
        assertEquals(0.5, SpatialGradient.fraction(GradientDirection.Diagonal, 1.0, 0.0), 1e-9); assertEquals(1.0, SpatialGradient.fraction(GradientDirection.Horizontal, 4.0, 0.0), 1e-9)
        assertEquals(2.5, SpatialGradient.glowRadius(100), 1e-9); assertEquals(1.86, SpatialGradient.glowRadius(null), 1e-9); assertTrue(SpatialGradient.glowRadius(1) < SpatialGradient.glowRadius(50))
        assertEquals(listOf("Sunset", "Cyberpunk", "Ocean", "Aurora", "Forest"), GradientPreset.entries.map { it.title })
        assertTrue(GradientPreset.entries.all { it.colors.size >= 2 })
    }

    // ---- Live effects ----

    @Test fun liveEffectsAreDeterministicAndStayInRange() {
        val lights = LiveEffectEngine.layout(listOf("a", "b", "c"), SpatialMode.Wave, ledCounts = mapOf("c" to 12))
        assertEquals(listOf(1.0 / 6, 0.5, 5.0 / 6), lights.map { it.position }); assertEquals(listOf(0, 0, 12), lights.map { it.ledCount })
        for (preset in LiveEffectPreset.entries) for (mode in SpatialMode.entries) {
            val config = LiveEffectConfig(preset, mode, speed = 1.5, intensity = 1.0, brightnessCap = 60)
            for (t in listOf(0.0, 0.37, 4.2, 61.5, 3600.0)) {
                val frame = LiveEffectEngine.frame(config, t, lights)
                assertEquals("$preset replays", frame, LiveEffectEngine.frame(config, t, lights))
                assertEquals(setOf("a", "b", "c"), frame.keys)
                for (f in frame.values) { assertTrue("$preset $t", f.brightness in 1..60); assertTrue(f.rgb in 0..0xFFFFFF) }
                assertEquals(12, frame.getValue("c").leds.size); assertTrue(frame.getValue("a").leds.isEmpty())
                assertTrue(frame.getValue("c").leds.all { it in 0..0xFFFFFF })
            }
        }
    }

    @Test fun liveEffectSpatialModes() {
        val ids = listOf("a", "b", "c", "d")
        fun frame(mode: SpatialMode, t: Double = 3.0) = LiveEffectEngine.frame(LiveEffectConfig(LiveEffectPreset.PrismaticWave, mode), t, LiveEffectEngine.layout(ids, mode))
        // Synchronized: one moment everywhere. Wave: a different one per light. Mirror: the same on both sides of the middle.
        assertEquals(1, frame(SpatialMode.Synchronized).values.toSet().size)
        assertEquals(4, frame(SpatialMode.Wave).values.map { it.rgb }.toSet().size)
        val mirror = frame(SpatialMode.Mirror)
        assertEquals(mirror["a"], mirror["d"]); assertEquals(mirror["b"], mirror["c"]); assertNotEquals(mirror["a"], mirror["b"])
        // It moves.
        assertNotEquals(frame(SpatialMode.Wave, 3.0), frame(SpatialMode.Wave, 4.0))
        // A strip covers its own slice of the wave, so its LEDs differ along its length.
        val strip = LiveEffectEngine.frame(LiveEffectConfig(LiveEffectPreset.PrismaticWave, SpatialMode.Wave), 1.0, listOf(EffectLight("s", 0.5, 10))).getValue("s").leds
        assertEquals(10, strip.toSet().size)

        // Floor Plan Sweep: left to right by pin, stretched to the full width; lights with no pin keep list order.
        val swept = LiveEffectEngine.layout(listOf("a", "b", "c"), SpatialMode.FloorPlanSweep, pinX = mapOf("a" to 0.9, "b" to 0.1, "c" to 0.5))
        assertEquals(listOf(1.0, 0.0, 0.5), swept.map { it.position })
        assertEquals(listOf(1.0, 0.0, 5.0 / 6), LiveEffectEngine.layout(listOf("a", "b", "c"), SpatialMode.FloorPlanSweep, pinX = mapOf("a" to 0.9, "b" to 0.1)).map { it.position })
        assertEquals(listOf(0.25, 0.75), LiveEffectEngine.layout(listOf("a", "b"), SpatialMode.Wave, pinX = mapOf("a" to 0.9, "b" to 0.1)).map { it.position })
        assertTrue(LiveEffectEngine.layout(emptyList(), SpatialMode.Wave).isEmpty())
        assertEquals(100, LiveEffectEngine.layout(listOf("a"), SpatialMode.Wave, ledCounts = mapOf("a" to 900)).single().ledCount)
    }

    @Test fun liveEffectSettings() {
        val wild = LiveEffectConfig(speed = 99.0, intensity = Double.NaN, brightnessCap = 500, customPalette = List(12) { it } + 0x1000000).clamped()
        assertEquals(4.0, wild.speed, 0.0); assertEquals(0.7, wild.intensity, 0.0); assertEquals(100, wild.brightnessCap); assertEquals(8, wild.customPalette.size)
        // Depth 0 holds every light at the cap; the cap is never exceeded.
        val still = LiveEffectConfig(LiveEffectPreset.Ocean, intensity = 0.0, brightnessCap = 40)
        assertTrue((0..50).all { LiveEffectEngine.sample(still, it * 0.3, 0.4).brightness == 40 })
        // Speed is time, scaled: twice as fast reaches the same frame in half the time.
        assertEquals(LiveEffectEngine.sample(LiveEffectConfig(LiveEffectPreset.Aurora, speed = 2.0), 5.0, 0.3), LiveEffectEngine.sample(LiveEffectConfig(LiveEffectPreset.Aurora, speed = 1.0), 10.0, 0.3))
        // A custom palette is used, and an empty one falls back to the preset's own.
        val custom = LiveEffectConfig(LiveEffectPreset.CustomPalette, intensity = 0.0, customPalette = listOf(0x00FF00, 0x00FF00))
        assertEquals(0x00FF00, LiveEffectEngine.sample(custom, 2.0, 0.1).rgb)
        assertNotEquals(0x00FF00, LiveEffectEngine.sample(custom.copy(customPalette = emptyList()), 2.0, 0.1).rgb)
        // Lightning: over ten minutes a storm is mostly dim, with flashes near full.
        val storm = (0 until 6000).map { LiveEffectEngine.sample(LiveEffectConfig(LiveEffectPreset.Thunderstorm, brightnessCap = 100), it * 0.1, 0.0).brightness }
        assertTrue(storm.max() > 80); assertTrue(storm.count { it < 45 } > storm.size / 2)
        // Bad clocks don't crash or go dark.
        assertTrue(LiveEffectEngine.sample(LiveEffectConfig(), Double.NaN, 0.0).brightness >= 1); assertTrue(LiveEffectEngine.sample(LiveEffectConfig(), -5.0, 0.0).brightness >= 1)

        assertEquals(LiveEffectPreset.Aurora, LiveEffectPreset.named("aurora")); assertEquals(LiveEffectPreset.FocusBreathe, LiveEffectPreset.named("Focus Breathe"))
        assertEquals(LiveEffectPreset.PrismaticWave, LiveEffectPreset.named("prism")); assertNull(LiveEffectPreset.named("au")); assertNull(LiveEffectPreset.named("disco"))
        assertEquals(9, LiveEffectPreset.entries.size); assertEquals(4, SpatialMode.entries.size)
        assertTrue((0L..200L).all { LiveEffectEngine.hash(it) in 0.0..1.0 }); assertEquals(LiveEffectEngine.hash(42), LiveEffectEngine.hash(42), 0.0)
        assertTrue(abs(LiveEffectEngine.noise(3.0) - LiveEffectEngine.noise(3.001)) < 0.01)
    }

    // ---- Adaptive daylight ----

    @Test fun solarTimes() {
        val (summerRise, summerSet) = CircadianEngine.solarTimes(172, 40.0)
        assertTrue("$summerRise", summerRise in 255..285); assertTrue("$summerSet", summerSet in 1155..1185)
        val (winterRise, winterSet) = CircadianEngine.solarTimes(355, 40.0)
        assertTrue(winterRise in 430..450); assertTrue(winterSet in 990..1010)
        val (rise, set) = CircadianEngine.solarTimes(80, 40.0)
        assertTrue(abs(rise - 360) <= 5); assertTrue(abs(set - 1080) <= 5)
        // Daylight saving moves the clock, not the sun.
        assertEquals(rise + 60 to set + 60, CircadianEngine.solarTimes(80, 40.0, clockOffsetMinutes = 60))
        // Seasons flip south of the equator; the equator barely changes.
        assertTrue(CircadianEngine.solarTimes(172, -40.0).let { it.second - it.first } < CircadianEngine.solarTimes(355, -40.0).let { it.second - it.first })
        assertTrue(CircadianEngine.solarTimes(172, 0.0).let { abs((it.second - it.first) - 720) } <= 2)
        // Past the polar circles the sun would never rise or set: latitude is held to ±65°, and nonsense falls back to 40°.
        assertEquals(CircadianEngine.solarTimes(355, 65.0), CircadianEngine.solarTimes(355, 89.0)); assertEquals(CircadianEngine.solarTimes(172, 40.0), CircadianEngine.solarTimes(172, Double.NaN))
        assertTrue(CircadianEngine.solarTimes(355, 89.0).let { it.first < it.second })
    }

    @Test fun daylightCurves() {
        val natural = CircadianSettings()
        assertEquals(CircadianTarget(6000, 100), CircadianEngine.target(natural, 720.0, 360, 1080))
        assertEquals(CircadianTarget(2700, 45), CircadianEngine.target(natural, 360.0, 360, 1080))
        assertEquals(CircadianTarget(3000, 70), CircadianEngine.target(natural, 1080.0, 360, 1080))
        // Through midnight, between the last point of the evening and the first of the morning.
        assertEquals(CircadianTarget(2200, 20), CircadianEngine.target(natural, 0.0, 360, 1080))
        assertEquals(CircadianEngine.target(natural, 30.0, 360, 1080), CircadianEngine.target(natural, 30.0 + 1440, 360, 1080)); assertEquals(CircadianEngine.target(natural, 1430.0, 360, 1080), CircadianEngine.target(natural, -10.0, 360, 1080))
        // Rising all morning, falling all afternoon, always a round 50 K inside what lights can show.
        val day = (0 until 1440 step 5).map { CircadianEngine.target(natural, it.toDouble(), 360, 1080) }
        assertTrue(day.all { it.kelvin % 50 == 0 && it.kelvin in 2000..9000 && it.brightness in 1..100 })
        assertTrue(day.subList(72, 144).zipWithNext().all { (a, b) -> b.kelvin >= a.kelvin }); assertTrue(day.subList(144, 264).zipWithNext().all { (a, b) -> b.kelvin <= a.kelvin })
        assertTrue(day.zipWithNext().all { (a, b) -> abs(a.kelvin - b.kelvin) <= 250 }) // No jumps a person would see.

        fun peak(curve: CircadianCurve) = (0 until 1440).maxBy { CircadianEngine.target(CircadianSettings(curve = curve), it.toDouble(), 360, 1080).kelvin }
        assertTrue(CircadianEngine.curve(CircadianSettings(curve = CircadianCurve.WarmFocus), 360, 1080).all { it.kelvin <= 4500 })
        assertTrue(peak(CircadianCurve.EarlyBird) < peak(CircadianCurve.Natural)); assertTrue(peak(CircadianCurve.NightOwl) > peak(CircadianCurve.Natural))
        assertEquals(96, CircadianEngine.curve(natural, 360, 1080).size); assertEquals(24, CircadianEngine.curve(natural, 360, 1080, 24).size)

        val custom = CircadianSettings(curve = CircadianCurve.Custom, custom = listOf(CircadianPoint(600, 3000, 40), CircadianPoint(1200, 5000, 80)))
        assertEquals(CircadianTarget(3000, 40), CircadianEngine.target(custom, 600.0, 360, 1080)); assertEquals(CircadianTarget(4000, 60), CircadianEngine.target(custom, 900.0, 360, 1080))
        assertEquals(CircadianTarget(4000, 60), CircadianEngine.target(custom, 180.0, 360, 1080)) // Halfway back round, overnight.
        assertEquals(CircadianTarget(9000, 100), CircadianEngine.target(custom.copy(custom = listOf(CircadianPoint(0, 99_999, 500))), 300.0, 360, 1080))
        assertEquals(CircadianTarget(4000, 80), CircadianEngine.target(custom.copy(custom = emptyList()), 300.0, 360, 1080))
        // Settings survive a save, and settings saved before a field existed still load.
        assertEquals(custom, LumaJson.decodeFromString(CircadianSettings.serializer(), LumaJson.encodeToString(CircadianSettings.serializer(), custom)))
        assertEquals(CircadianSettings(enabled = true), LumaJson.decodeFromString(CircadianSettings.serializer(), """{"enabled":true,"future":1}"""))
    }

    @Test fun daylightSendsOnlyWhatMatters() {
        val at = CircadianTarget(4000, 60)
        assertTrue(CircadianEngine.differs(null, at, false)); assertFalse(CircadianEngine.differs(at, at.copy(kelvin = 4050), false)); assertTrue(CircadianEngine.differs(at, at.copy(kelvin = 3900), false))
        assertFalse(CircadianEngine.differs(at, at.copy(brightness = 90), adjustBrightness = false)); assertTrue(CircadianEngine.differs(at, at.copy(brightness = 63), adjustBrightness = true))
        assertFalse(CircadianEngine.differs(at, at.copy(brightness = 62), adjustBrightness = true))
        // A person's color or brightness pauses the light; switching it hands it back; anything else is none of its business.
        assertEquals(true, CircadianEngine.pausesOn(CapabilityCommand.rgb(0xFF0000))); assertEquals(true, CircadianEngine.pausesOn(CapabilityCommand.kelvin(3000))); assertEquals(true, CircadianEngine.pausesOn(CapabilityCommand.brightness(40)))
        assertEquals(false, CircadianEngine.pausesOn(CapabilityCommand.power(false))); assertEquals(false, CircadianEngine.pausesOn(CapabilityCommand.power(true)))
        assertNull(CircadianEngine.pausesOn(CapabilityCommand("devices.capabilities.toggle", DreamView.INSTANCE, kotlinx.serialization.json.JsonPrimitive(1))))
        assertEquals(1.0, CircadianEngine.sunHeight(720.0, 360, 1080), 1e-9); assertEquals(0.0, CircadianEngine.sunHeight(360.0, 360, 1080), 1e-9)
        assertEquals(-1.0, CircadianEngine.sunHeight(0.0, 360, 1080), 1e-9); assertTrue(CircadianEngine.sunHeight(1200.0, 360, 1080) < 0); assertEquals(-1.0, CircadianEngine.sunHeight(700.0, 800, 800), 0.0)
    }

    // ---- Sleep Fade and Sunrise Wake-Up ----

    @Test fun sleepFade() {
        val plan = TransitionPlan(TransitionKind.SleepFade, 1800.0, brightness = 80, kelvin = 4000)
        assertEquals(TransitionSample(false, 80, 4000, null), TransitionEngine.sample(plan, 0.0))
        val end = TransitionEngine.sample(plan, 1800.0)
        assertTrue(end.finished); assertEquals(1, end.brightness); assertEquals(TransitionEngine.EMBERS.last(), end.rgb); assertNull(end.kelvin)
        // Dimmer all the way down; white warms to 2000 K, then embers take over for the last stretch.
        val ramp = (0..1800 step 10).map { TransitionEngine.sample(plan, it.toDouble()) }
        assertTrue(ramp.zipWithNext().all { (a, b) -> b.brightness <= a.brightness })
        assertTrue(ramp.all { (it.kelvin == null) != (it.rgb == null) })
        val whites = ramp.takeWhile { it.kelvin != null }
        assertTrue(whites.size in 120..130); assertTrue(whites.zipWithNext().all { (a, b) -> b.kelvin!! <= a.kelvin!! }); assertEquals(2000, whites.last().kelvin)
        assertTrue(ramp.drop(whites.size).all { it.rgb != null })

        // Start: where to begin. No power command: a fade never turns a light on.
        assertEquals(listOf(CapabilityCommand.brightness(80), CapabilityCommand.kelvin(4000)), TransitionEngine.commands(plan, 0.0))
        // Nothing changed, nothing sent; only what changed is sent.
        assertTrue(TransitionEngine.commands(plan, 0.0, 0.0).isEmpty())
        assertTrue(TransitionEngine.commands(plan, 900.0, 885.0).all { it.instance in setOf("brightness", "colorTemperatureK") })
        // The end: off, once.
        assertEquals(listOf(CapabilityCommand.power(false)), TransitionEngine.commands(plan, 1800.0, 1785.0))
        assertEquals(listOf(CapabilityCommand.power(false)), TransitionEngine.commands(plan, 5000.0)); assertTrue(TransitionEngine.commands(plan, 1815.0, 1800.0).isEmpty())

        // A white-only light never gets a color, and spends the whole fade warming.
        val white = (0..1800 step 10).map { TransitionEngine.sample(plan.copy(color = false), it.toDouble()) }
        assertTrue(white.all { it.rgb == null }); assertEquals(2000, white.last().kelvin); assertTrue(white.zipWithNext().all { (a, b) -> b.kelvin!! <= a.kelvin!! })
    }

    @Test fun sunriseWake() {
        val plan = TransitionPlan(TransitionKind.SunriseWake, 600.0, brightness = 100)
        assertEquals(5600, plan.kelvin)
        // On first, at its dimmest and reddest.
        assertEquals(listOf(CapabilityCommand.power(true), CapabilityCommand.brightness(1), CapabilityCommand.rgb(TransitionEngine.DAWN.first())), TransitionEngine.commands(plan, 0.0))
        assertFalse(TransitionEngine.commands(plan, 30.0, 0.0).any { it.instance == "powerSwitch" })
        val ramp = (0..600 step 5).map { TransitionEngine.sample(plan, it.toDouble()) }
        assertTrue(ramp.zipWithNext().all { (a, b) -> b.brightness >= a.brightness })
        assertEquals(TransitionSample(true, 100, 5600, null), ramp.last()); assertTrue(ramp.dropLast(1).none { it.finished })
        val dawn = ramp.takeWhile { it.rgb != null }
        assertTrue(dawn.size in 40..44); assertTrue(ramp.drop(dawn.size).all { it.kelvin != null })
        assertTrue(ramp.drop(dawn.size).zipWithNext().all { (a, b) -> b.kelvin!! >= a.kelvin!! })
        // The light stays on at the end.
        assertFalse(TransitionEngine.commands(plan, 600.0, 595.0).any { it.instance == "powerSwitch" })
        assertTrue((0..600 step 5).all { t -> TransitionEngine.sample(plan.copy(color = false), t.toDouble()).rgb == null })
    }

    @Test fun transitionClock() {
        val plan = TransitionPlan(TransitionKind.SleepFade, 1800.0)
        assertEquals(0.0, TransitionEngine.progress(plan, -5.0), 0.0); assertEquals(0.0, TransitionEngine.progress(plan, Double.NaN), 0.0)
        assertEquals(0.5, TransitionEngine.progress(plan, 900.0), 0.0); assertEquals(1.0, TransitionEngine.progress(plan, 99_999.0), 0.0)
        assertEquals(1.0, TransitionEngine.progress(plan.copy(durationSeconds = 0.0), 0.0), 0.0)
        assertEquals(1800, TransitionEngine.remainingSeconds(plan, 0.0)); assertEquals(845, TransitionEngine.remainingSeconds(plan, 955.0)); assertEquals(0, TransitionEngine.remainingSeconds(plan, 4000.0))
        assertEquals("14:05", TransitionEngine.countdown(845)); assertEquals("1:02:30", TransitionEngine.countdown(3750)); assertEquals("0:00", TransitionEngine.countdown(-3)); assertEquals("0:09", TransitionEngine.countdown(9))
        // About 120 steps a ramp, never faster than a cloud-only light can take.
        assertEquals(15.0, TransitionEngine.tickSeconds(plan), 0.0); assertEquals(2.0, TransitionEngine.tickSeconds(plan.copy(durationSeconds = 60.0)), 0.0); assertEquals(30.0, TransitionEngine.tickSeconds(plan.copy(durationSeconds = 36_000.0)), 0.0)
        assertEquals(listOf(5, 15, 30, 60), TransitionKind.SleepFade.minutes); assertEquals(listOf(10, 15, 30), TransitionKind.SunriseWake.minutes)
    }

    // ---- Quick commands ----

    private val office = LightDevice("o1", "H6008", "Desk Lamp", room = "Office")
    private val shelf = LightDevice("o2", "H6008", "Shelf", room = "Office")
    private val bed = LightDevice("b1", "H6008", "Bedside", room = "Bedroom")
    private val living = LightDevice("l1", "H619A", "TV Strip", room = "Living Room")
    private val sensor = LightDevice("s1", "H5179", "Thermometer", room = "Office", deviceType = "devices.types.thermometer")
    private val home = listOf(office, shelf, bed, living, sensor)
    private val everyLight = listOf("o1", "o2", "b1", "l1")
    private val scenes = listOf(LightScene(id = "movie", name = "Movie Night", steps = emptyList()), LightScene(id = "focus", name = "Deep Focus", steps = emptyList()))
    private fun first(query: String) = QuickCommand.suggest(query, home, scenes).firstOrNull()?.actions

    @Test fun quickCommandsUnderstandRoomsLightsAndValues() {
        assertEquals(listOf(QuickAction.Brightness(listOf("o1", "o2"), 40)), first("office 40%"))
        assertEquals(listOf(QuickAction.Power(listOf("b1"), false)), first("bed off"))
        assertEquals(listOf(QuickAction.Kelvin(listOf("l1"), 2700)), first("living warm"))
        assertEquals(listOf(QuickAction.Kelvin(listOf("l1"), 2700)), first("Turn the living room to warm"))
        assertEquals(listOf(QuickAction.Power(everyLight, true)), first("all on")); assertEquals(listOf(QuickAction.Power(everyLight, true)), first("everything on"))
        // "off" is the command, not the start of "Office".
        assertEquals(listOf(QuickAction.Power(everyLight, false)), first("off"))
        assertEquals(listOf(QuickAction.Kelvin(everyLight, 2700)), first("2700k")); assertEquals(listOf(QuickAction.Kelvin(everyLight, 6500)), first("6500 K"))
        assertEquals(listOf(QuickAction.Kelvin(everyLight, 9000)), first("9900k")) // Held to what lights can show.
        assertEquals(listOf(QuickAction.Color(listOf("o1", "o2"), 0x0A84FF), QuickAction.Brightness(listOf("o1", "o2"), 20)), first("office blue 20"))
        assertEquals(listOf(QuickAction.Power(listOf("b1"), true), QuickAction.Brightness(listOf("b1"), 100)), first("bedside on full"))
        // A light by name, and by the start of each word.
        assertEquals(listOf(QuickAction.Power(listOf("l1"), false)), first("tv strip off")); assertEquals(listOf(QuickAction.Brightness(listOf("o1"), 20)), first("desk dim"))
        assertEquals(listOf(QuickAction.Power(listOf("l1"), true)), first("liv ro on"))
        // Sensors are never targets.
        assertTrue(QuickCommand.suggest("all off", home, scenes).first().actions.none { it is QuickAction.Power && "s1" in it.ids })
        val said = QuickCommand.suggest("office 40%", home, scenes).first()
        assertEquals("Office: 40%", said.title); assertEquals("2 lights", said.detail)
    }

    @Test fun quickCommandsStartEffectsRampsAndScenes() {
        assertEquals(listOf(QuickAction.Effect(everyLight, LiveEffectPreset.Aurora)), first("aurora"))
        assertEquals(1, QuickCommand.suggest("aurora", home, scenes).size) // The typed command, not a second copy of it.
        assertEquals(listOf(QuickAction.Effect(listOf("b1"), LiveEffectPreset.FocusBreathe)), first("bed focus breathe"))
        assertEquals(listOf(QuickAction.Transition(everyLight, TransitionKind.SleepFade, 15)), first("sleep 15")); assertEquals(listOf(QuickAction.Transition(everyLight, TransitionKind.SleepFade, 15)), first("sleep"))
        assertEquals(listOf(QuickAction.Transition(listOf("b1"), TransitionKind.SunriseWake, 30)), first("bedroom sunrise 30 min")); assertEquals(listOf(QuickAction.Transition(listOf("b1"), TransitionKind.SunriseWake, 15)), first("bed wake"))
        assertEquals(listOf(QuickAction.Scene("movie")), first("movie")); assertEquals(listOf(QuickAction.Scene("focus")), first("deep f"))
        // Empty: the everyday ones.
        val idle = QuickCommand.suggest("  ", home, scenes)
        assertEquals(listOf("All on", "All off", "Movie Night", "Deep Focus"), idle.take(4).map { it.title }); assertEquals(4 + 8, idle.size)
        assertEquals(idle.size, idle.map { it.id }.toSet().size)
    }

    @Test fun quickCommandsNeverGuess() {
        // Half a thought, or a word it doesn't know, does nothing rather than something.
        assertTrue(QuickCommand.suggest("liv", home, scenes).isEmpty()); assertTrue(QuickCommand.suggest("xyzzy", home, scenes).isEmpty())
        assertTrue(QuickCommand.suggest("office", home, scenes).isEmpty()); assertTrue(QuickCommand.suggest("office frobnicate", home, scenes).isEmpty())
        assertTrue(QuickCommand.suggest("150", home, scenes).isEmpty()); assertTrue(QuickCommand.suggest("0%", home, scenes).isEmpty())
        assertTrue(QuickCommand.suggest("all on", listOf(sensor), scenes).isEmpty()); assertEquals(listOf("Movie Night", "Deep Focus"), QuickCommand.suggest("", listOf(sensor), scenes).map { it.title })
        // Accents and case don't matter.
        val salon = LightDevice("x", "H6008", "Lampe", room = "Séjour")
        assertEquals(listOf(QuickAction.Power(listOf("x"), true)), QuickCommand.suggest("SEJOUR on", listOf(salon), emptyList()).first().actions)
    }
}
