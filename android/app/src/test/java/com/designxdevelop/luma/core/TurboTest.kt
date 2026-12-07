package com.designxdevelop.luma.core

import com.designxdevelop.luma.HeadlessScene
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Base64
import java.util.Collections
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/** Speed work: the concurrent cloud scheduler, per-LED LAN packets, round-trip timing, scene waves, and saved-home compatibility. */
class TurboTest {
    private fun cloudLight(id: String) = LightDevice(id, "H6008", "Bulb $id", capabilities = listOf(Capability("devices.capabilities.on_off", "powerSwitch")))
    private val ok = """{"code":200}""".toByteArray()

    /** A transport that takes [millis] per request and records how many ran at once. */
    private class Slow(val millis: Long, val ok: ByteArray) : GoveeCloud.Transport {
        val running = AtomicInteger(); val peak = AtomicInteger(); val calls = Collections.synchronizedList(mutableListOf<String>())
        override fun send(method: String, url: String, headers: Map<String, String>, body: ByteArray?): GoveeCloud.Response {
            peak.accumulateAndGet(running.incrementAndGet(), ::maxOf)
            calls += body?.decodeToString().orEmpty()
            try { Thread.sleep(millis) } finally { running.decrementAndGet() }
            return GoveeCloud.Response(200, ok)
        }
    }

    private suspend fun until(what: String, condition: () -> Boolean) = withTimeout(5_000) { while (!condition()) delay(2) }.let { assertTrue(what, condition()) }

    // ---- Cloud ----

    @Test fun cloudRequestsToDifferentLightsOverlapOnTheWire() = runBlocking {
        val transport = Slow(250, ok)
        val cloud = GoveeCloud("key", transport)
        (1..4).map { n -> async(Dispatchers.Default) { cloud.control(cloudLight("L$n"), CapabilityCommand.power(true)) } }.awaitAll()
        assertEquals(4, transport.calls.size)
        // 84 ms apart, 250 ms each: at least two are always in flight together. One at a time would mean a mutex is back.
        assertTrue("peak ${transport.peak.get()}", transport.peak.get() >= 2)
        assertEquals(0, cloud.inFlight); assertEquals(0, cloud.queued)
    }

    @Test fun slotsGoToTheHighestPriorityThatIsReady() = runBlocking {
        val clock = AtomicLong(0)
        val slots = CloudSlots { clock.get() }
        slots.acquire(GoveeCloud.Priority.CONTROL.level, "first", null) // The account is now busy until 84.
        val order = Collections.synchronizedList(mutableListOf<String>())
        val jobs = listOf(GoveeCloud.Priority.BACKGROUND, GoveeCloud.Priority.INTERACTIVE, GoveeCloud.Priority.CONTROL).map { p ->
            // Queued lowest first, so arrival order alone would run them backwards.
            launch(Dispatchers.Default) { slots.acquire(p.level, p.name, null); order += p.name }.also { until("${p.name} queued") { slots.waiting == order.size + (p.ordinal + 1) } }
        }
        for (served in 1..3) { clock.addAndGet(1_000); until("slot $served taken") { order.size == served } }
        jobs.forEach { it.join() }
        assertEquals(listOf("CONTROL", "INTERACTIVE", "BACKGROUND"), order)
        assertEquals(0, slots.waiting)
    }

    @Test fun aLightInsideItsOwnSecondNeverHoldsUpAnotherLight() = runBlocking {
        val clock = AtomicLong(0)
        val slots = CloudSlots { clock.get() }
        slots.acquire(2, "A", null)
        val again = launch(Dispatchers.Default) { slots.acquire(2, "A", null) } // Ready at 1000.
        until("A queued") { slots.waiting == 1 }
        clock.set(CloudSlots.ACCOUNT_MS)
        withTimeout(2_000) { slots.acquire(0, "B", null) } // Lower priority, different light: goes now.
        assertTrue(again.isActive); assertEquals(1, slots.waiting)
        // A repeated read of the same thing waits 2 s; a different read doesn't.
        clock.set(500); slots.acquire(1, "C", "device/state:C")
        val reread = launch(Dispatchers.Default) { slots.acquire(1, "C", "device/state:C") }
        until("C queued") { slots.waiting == 2 }
        clock.set(1_600)
        again.join(); assertTrue(reread.isActive) // C's own second has passed, its read's two seconds haven't.
        clock.set(2_600); reread.join()
        assertEquals(0, slots.waiting)
    }

    @Test fun rateLimitPausesEveryRequestAndErrorsNameNoSecrets() = runBlocking {
        val clock = AtomicLong(0)
        val slots = CloudSlots { clock.get() }
        // A waiter sleeps for real until its slot is due, so the pause here is short; Retry-After's 2 s to 1 h is checked below.
        slots.pauseAccount(300)
        val waiting = launch(Dispatchers.Default) { slots.acquire(2, "A", null) }
        until("queued") { slots.waiting == 1 }
        clock.set(299); delay(450); assertTrue(waiting.isActive)
        clock.set(300); withTimeout(2_000) { waiting.join() }

        var calls = 0
        val down = GoveeCloud("secret-key") { _, _, _, _ -> calls++; throw java.net.UnknownHostException("openapi.api.govee.com") }
        val light = cloudLight("AA:BB:CC")
        val command = assertThrows(LumaException::class.java) { runBlocking { down.control(light, CapabilityCommand.power(true)) } }
        assertEquals("Govee cloud could not resolve openapi.api.govee.com while sending a command. Govee may or may not have applied it; it was not retried. LAN control is unaffected.", command.message)
        assertEquals(1, calls)
        val read = assertThrows(LumaException::class.java) { runBlocking { down.stateAndReadings(light, GoveeCloud.Priority.BACKGROUND) } }
        assertEquals("Govee cloud could not resolve openapi.api.govee.com while reading light state after 2 attempts. LAN control is unaffected.", read.message)
        assertEquals(3, calls)
        for (m in listOf(command.message!!, read.message!!)) { assertFalse(m.contains("secret-key")); assertFalse(m.contains("AA:BB:CC")); assertFalse(m.contains("Bulb")) }
        assertEquals(2_000, GoveeCloud.retryAfterMillis("0")); assertEquals(60_000, GoveeCloud.retryAfterMillis(null)); assertEquals(3_600_000, GoveeCloud.retryAfterMillis("99999"))
    }

    // ---- Headless scenes (schedule alarms, the widget, the watch) ----

    @Test fun headlessSceneSendsLightsTogetherAndOneLightInOrder() = runBlocking {
        val transport = Slow(250, ok)
        val cloud = GoveeCloud("key", transport)
        val lights = (1..4).map { cloudLight("L$it") }
        val on = CapabilityCommand.power(true)
        assertEquals(0, HeadlessScene.run(lights.map { SceneStep(deviceID = it.id, command = on) }, lights, cloud))
        assertEquals(4, transport.calls.size)
        assertTrue("peak ${transport.peak.get()}", transport.peak.get() >= 2)

        // One light's own steps keep their order, with another light's step between them in the list.
        val ordered = Slow(10, ok)
        val steps = listOf(SceneStep(deviceID = "L1", command = on), SceneStep(deviceID = "L2", command = on), SceneStep(deviceID = "L1", command = CapabilityCommand.power(false)))
        assertEquals(0, HeadlessScene.run(steps, lights, GoveeCloud("key", ordered)))
        assertEquals(listOf(1, 0), ordered.calls.map { LumaJson.parseToJsonElement(it)["payload"] }.filter { it["device"].str == "L1" }.map { it["capability"]["value"].num!!.toInt() })

        // A failure in one lane is counted and doesn't stop the others.
        val flaky = GoveeCloud("key") { _, _, _, body -> if (body!!.decodeToString().contains("\"L2\"")) throw java.net.SocketTimeoutException() else GoveeCloud.Response(200, ok) }
        assertEquals(2, HeadlessScene.run(lights.map { SceneStep(deviceID = it.id, command = on) } + SceneStep(deviceID = "gone", command = on), lights, flaky))
    }

    @Test fun sceneWaves() {
        fun step(id: String, delay: Int = 0) = SceneStep(deviceID = id, command = CapabilityCommand.power(true), delayMilliseconds = delay)
        val a1 = step("A"); val b1 = step("B"); val a2 = step("A"); val c = step("C", 500); val a3 = step("A")
        assertEquals(listOf(SceneWaves.Wave(0, listOf(listOf(a1, a2), listOf(b1))), SceneWaves.Wave(500, listOf(listOf(c), listOf(a3)))), SceneWaves.plan(listOf(a1, b1, a2, c, a3)))
        assertEquals(listOf(SceneWaves.Wave(300, listOf(listOf(c.copy(delayMilliseconds = 300))))), SceneWaves.plan(listOf(c.copy(delayMilliseconds = 300))))
        assertTrue(SceneWaves.plan(emptyList()).isEmpty())
    }

    // ---- LAN: per-LED frames, raw frames, timing ----

    @Test fun razerAndPtRealPackets() {
        assertEquals("""{"msg":{"cmd":"razer","data":{"pt":"uwABsQEK"}}}""", LanPacket.razerEnable().decodeToString())
        assertEquals("""{"msg":{"cmd":"razer","data":{"pt":"uwABsQAL"}}}""", LanPacket.razerDisable().decodeToString())
        val frame = byteArrayOf(0xBB.toByte(), 0, 8, 0xB0.toByte(), 1, 2, 0xFF.toByte(), 0, 0, 0, 0xFF.toByte(), 0, 0)
        assertArrayEquals(frame, LanPacket.razerPayload(listOf(0xFF0000, 0x00FF00)))
        assertEquals("""{"msg":{"cmd":"razer","data":{"pt":"${Base64.getEncoder().encodeToString(frame)}"}}}""", LanPacket.razerFrame(listOf(0xFF0000, 0x00FF00)).decodeToString())
        // 100 LEDs: the length is two bytes, and the last byte is the XOR of everything before it.
        val long = LanPacket.razerPayload(List(100) { 0x123456 })
        assertEquals(307, long.size); assertEquals(1, long[1].toInt()); assertEquals(0x2E, long[2].toInt()); assertEquals(100, long[5].toInt())
        assertEquals(GoveeBle.checksum(long, long.size - 1), long.last())
        assertThrows(LumaException::class.java) { LanPacket.razerPayload(emptyList()) }
        assertThrows(LumaException::class.java) { LanPacket.razerPayload(List(101) { 0 }) }
        assertThrows(LumaException::class.java) { LanPacket.razerPayload(listOf(0x1000000)) }

        val on = GoveeBle.power(true)
        assertEquals("""{"msg":{"cmd":"ptReal","data":{"command":["${Base64.getEncoder().encodeToString(on)}"]}}}""", LanPacket.ptReal(listOf(on)).decodeToString())
        assertThrows(LumaException::class.java) { LanPacket.ptReal(emptyList()) }
        assertThrows(LumaException::class.java) { LanPacket.ptReal(listOf(on.copyOf(19))) }
        assertThrows(LumaException::class.java) { LanPacket.ptReal(listOf(on.copyOf().also { it[19] = (it[19] + 1).toByte() })) }
    }

    @Test fun roundTripTimes() {
        val t = RttTracker()
        assertNull(t.medianRTTMs); assertNull(t.received("10.0.0.5", 1_000_000)) // Nothing was waiting.
        t.sent("10.0.0.5", 0); assertEquals(12.3, t.received("10.0.0.5", 12_340_000)!!, 0.0); assertEquals(12.3, t["10.0.0.5"]!!, 0.0)
        // A second probe while the first is in flight doesn't restart the clock…
        t.sent("10.0.0.5", 0); t.sent("10.0.0.5", 5_000_000); assertEquals(20.0, t.received("10.0.0.5", 20_000_000)!!, 0.0)
        // …but one sent after the first was lost does.
        t.sent("10.0.0.5", 0); t.sent("10.0.0.5", 2_000_000_000); assertEquals(10.0, t.received("10.0.0.5", 2_010_000_000)!!, 0.0)
        // A reply to the shared multicast scan is timed from the scan.
        assertEquals(40.0, t.received("10.0.0.6", 50_000_000, fallbackSentAt = 10_000_000)!!, 0.0)
        assertEquals(25.0, t.medianRTTMs!!, 0.0)
        t.sent("10.0.0.7", 0); t.received("10.0.0.7", 30_000_000)
        assertEquals(30.0, t.medianRTTMs!!, 0.0)
        assertEquals(mapOf("10.0.0.5" to 10.0, "10.0.0.6" to 40.0, "10.0.0.7" to 30.0), t.rttByIP)
        // A reply from before the probe, or six seconds late, isn't a measurement.
        t.sent("10.0.0.8", 5_000_000); assertNull(t.received("10.0.0.8", 1_000_000))
        t.sent("10.0.0.8", 0); assertNull(t.received("10.0.0.8", 6_000_000_000)); assertNull(t["10.0.0.8"])
        t.clear(); assertNull(t.medianRTTMs)
    }

    // ---- Saved home ----

    @Test fun newLightFieldsKeepOldHomesReadableAndOmitNulls() {
        val old = """{"id":"AA:BB","sku":"H6008","name":"Bulb","room":"Office","ip":"192.168.1.23"}"""
        val light = LumaJson.decodeFromString(LightDevice.serializer(), old)
        assertNull(light.lastKnownIP); assertNull(light.lanRTTMs); assertNull(light.razerCapable)
        assertEquals("192.168.1.23", light.lanAddress)
        val saved = LumaJson.encodeToString(LightDevice.serializer(), light)
        for (key in listOf("lastKnownIP", "lanRTTMs", "razerCapable")) assertFalse(key, saved.contains(key))
        val full = light.copy(ip = null, lastKnownIP = "192.168.1.23", lanRTTMs = 8.4, razerCapable = true)
        assertEquals(full, LumaJson.decodeFromString(LightDevice.serializer(), LumaJson.encodeToString(LightDevice.serializer(), full)))
        // A remembered address is enough to send to, not enough to call the light "on this network".
        assertEquals("192.168.1.23", full.lanAddress); assertTrue(full.supports("brightness")); assertFalse(full.supportsMultiZoneLAN)
        assertTrue(full.copy(ip = "192.168.1.23").supportsMultiZoneLAN); assertFalse(light.supportsMultiZoneLAN)
        assertEquals(20, light.razerLedCount)
        val strip = Demo.home().devices.first { it.id == "demo-strip" }
        assertEquals(SegmentPaint.all(strip).first { it.isColor }.indexes.size, strip.razerLedCount)
        // A backup made from a home with the new fields still decodes.
        val home = SavedHome(devices = listOf(full))
        HomeBackup.decode(HomeBackup.of(home).encode().toByteArray())
    }

    // ---- Strips: screen and spectrum ----

    @Test fun stripsFollowThePictureAndTheSpectrum() {
        fun cell(c: LinearColor) = doubleArrayOf(1.0, c.r, c.g, c.b, 1.0, c.r, c.g, c.b)
        val picture = ScreenGrid(2, 1, cell(LinearColor(1.0, 0.0, 0.0)) + cell(LinearColor(0.0, 0.0, 1.0)))
        val leds = picture.sampleStrip(ScreenRegion.Full, 4, 0.2, false, 100.0)
        assertEquals(4, leds.size)
        fun red(c: Int) = c shr 16 and 255
        fun blue(c: Int) = c and 255
        assertTrue(leds.take(2).all { red(it) > 200 && blue(it) == 0 }); assertTrue(leds.takeLast(2).all { blue(it) > 200 && red(it) == 0 })
        // More LEDs than grid cells: the split is by coverage, so the middle LED of three is a mix.
        val three = picture.sampleStrip(ScreenRegion.Full, 3, 0.2, false, 100.0)
        assertTrue(red(three[1]) > 0 && blue(three[1]) > 0)
        // Brightness is baked in: half the cap, darker LEDs.
        assertTrue(red(picture.sampleStrip(ScreenRegion.Full, 4, 0.2, false, 30.0)[0]) < red(leds[0]))
        assertEquals(List(4) { 0 }, picture.sampleStrip(ScreenRegion.Full, 4, 0.2, false, 0.0))
        assertEquals(List(2) { 0 }, ScreenGrid.uniform(LinearColor.BLACK).sampleStrip(ScreenRegion.Full, 2, 0.2, false, 100.0))
        assertTrue(picture.sampleStrip(ScreenRegion.Full, 0, 0.2, false, 100.0).isEmpty()); assertEquals(100, picture.sampleStrip(ScreenRegion.Full, 500, 0.2, false, 100.0).size)
        // A strip on a vertical edge runs top to bottom.
        val tall = ScreenGrid(1, 2, cell(LinearColor(1.0, 0.0, 0.0)) + cell(LinearColor(0.0, 0.0, 1.0)))
        val side = tall.sampleStrip(ScreenRegion.EdgeLeft, 2, 0.5, false, 100.0)
        assertTrue(red(side[0]) > 200 && blue(side[1]) > 200)

        val bass = AudioLevels.of(1.0, doubleArrayOf(1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0))!!
        val spectrum = AudioReactive.spectrumStrip(bass, 8, 100.0)
        assertEquals(0xFF0000, spectrum[0]); assertEquals(List(7) { 0 }, spectrum.drop(1))
        assertEquals(0x800000, AudioReactive.spectrumStrip(bass, 8, 50.0)[0])
        assertEquals(List(5) { 0 }, AudioReactive.spectrumStrip(AudioLevels.of(0.0, DoubleArray(8))!!, 5, 100.0))
        // Between two bands a LED takes a share of each.
        val mixed = AudioReactive.spectrumStrip(bass, 15, 100.0)
        assertTrue(mixed[1] != 0 && red(mixed[1]) < 255)
        assertTrue(AudioReactive.spectrumStrip(bass, 0, 100.0).isEmpty()); assertEquals(100, AudioReactive.spectrumStrip(bass, 400, 100.0).size)
    }

    // ---- Bluetooth profiles ----

    @Test fun bluetoothProfilesCoverDocumentedLightsOnly() {
        val tv = BleProfile.Feature.entries.toSet()
        assertEquals(tv, BleProfile.resolve("H6099", null)!!.features); assertEquals(0x3FFF, BleProfile.resolve("H6099", null)!!.wholeMask)
        assertEquals(tv, BleProfile.resolve("H6097", GoveeBle.Pact(1, 1))!!.features)
        assertEquals(setOf(BleProfile.Feature.Power, BleProfile.Feature.Brightness), BleProfile.resolve("H6097", GoveeBle.Pact(9, 9))!!.features)
        assertEquals(setOf(BleProfile.Feature.Power, BleProfile.Feature.Brightness, BleProfile.Feature.Color, BleProfile.Feature.DreamView), BleProfile.resolve("H66A0", null)!!.features)
        assertArrayEquals(GoveeBle.color(1, 2, 3, 0x3FFF), BleProfile.resolve("H6099", null)!!.colorFrame(1, 2, 3))
        for (unknown in listOf("H6127", "H6001", "H7021", "H5075", "")) assertNull(unknown, BleProfile.resolve(unknown, null))

        // Classic lights: one RGB for the whole light, 0x02 or (bulbs, revised strips) 0x0D, which also takes white.
        val strip = BleProfile.resolve("h6159", null)!!
        assertEquals(BleProfile.ColorGrammar.ClassicRGB, strip.colorGrammar); assertFalse(strip.supportsKelvin); assertFalse(strip.supports(BleProfile.Feature.DreamView))
        assertArrayEquals(GoveeBle.classicColor(1, 2, 3), strip.colorFrame(1, 2, 3))
        assertArrayEquals(GoveeBle.frame(0x33, 0x05, 0x02, 1, 2, 3), GoveeBle.classicColor(1, 2, 3))
        val revised = BleProfile.resolve("H6159", GoveeBle.Pact(2, 1))!!
        assertTrue(revised.supportsKelvin); assertArrayEquals(GoveeBle.frame(0x33, 0x05, 0x0D, 1, 2, 3), revised.colorFrame(1, 2, 3))
        assertTrue(BleProfile.resolve("H6008", null)!!.supportsKelvin); assertFalse(BleProfile.resolve("H6163", null)!!.supportsKelvin)

        // Segmented lights: the H6099 grammar with each model's own whole-light mask.
        for ((model, mask) in listOf("H6056" to 0x003F, "H6076" to 0x007F, "H619A" to 0x03FF, "H61A0" to 0x7FFF, "H6199" to 0x7FFF)) {
            val p = BleProfile.resolve(model, null)!!
            assertEquals(model, mask, p.wholeMask); assertFalse(p.supportsKelvin)
            assertArrayEquals(GoveeBle.color(9, 8, 7, mask), p.colorFrame(9, 8, 7))
            assertEquals(setOf(BleProfile.Feature.Power, BleProfile.Feature.Brightness, BleProfile.Feature.Color), p.features)
        }

        val white = GoveeBle.kelvin(2700)
        assertTrue(GoveeBle.isValidFrame(white))
        assertArrayEquals(byteArrayOf(0x33, 0x05, 0x0D), white.copyOf(3)); assertEquals(0x0A, white[6].toInt()); assertEquals(0x8C.toByte(), white[7])
        assertArrayEquals(white.copyOfRange(3, 6), white.copyOfRange(8, 11)); assertEquals(0xFF.toByte(), white[3])
        assertTrue((GoveeBle.kelvin(9000)[5].toInt() and 255) > (white[5].toInt() and 255)) // Cooler white carries more blue.
        assertThrows(LumaException::class.java) { GoveeBle.kelvin(1999) }; assertThrows(LumaException::class.java) { GoveeBle.kelvin(9001) }
    }
}
