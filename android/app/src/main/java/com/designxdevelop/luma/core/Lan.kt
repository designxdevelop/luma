package com.designxdevelop.luma.core

import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject
import java.net.DatagramPacket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.MulticastSocket
import kotlin.concurrent.thread
import kotlin.math.round

/** Pure wire helpers for Govee's documented LAN API (port of `LANPacket` in GoveeLAN.swift). */
object LanPacket {
    const val MULTICAST = "239.255.255.250"
    const val SCAN_PORT = 4001
    const val LISTEN_PORT = 4002
    const val CONTROL_PORT = 4003

    data class Status(val power: Boolean, val brightness: Int, val rgb: Int, val kelvin: Int)
    sealed interface Received {
        data class Discovery(val device: LightDevice) : Received
        data class DevStatus(val status: Status) : Received
    }

    fun envelope(command: String, data: JsonObject = JsonObject(emptyMap())): ByteArray =
        buildJsonObject { putJsonObject("msg") { put("cmd", command); put("data", data) } }.toString().toByteArray()

    fun scan() = envelope("scan", buildJsonObject { put("account_topic", "reserve") })
    fun devStatus() = envelope("devStatus")

    fun isUnicastIPv4(ip: String): Boolean {
        val parts = ip.split(".")
        if (parts.size != 4 || parts.any { it.isEmpty() || it.length > 3 || !it.all(Char::isDigit) || it.toInt() > 255 }) return false
        val first = parts[0].toInt()
        return first in 1..223 && first != 127
    }

    fun control(command: CapabilityCommand): ByteArray {
        val n = command.value.num
        if (n == null || !n.isFinite() || round(n) != n || n < 0 || n > 0xFFFFFF) throw LumaException("LAN commands require a valid integer value.")
        val v = n.toInt()
        return when {
            command.type == "devices.capabilities.on_off" && command.instance == "powerSwitch" && v in 0..1 ->
                envelope("turn", buildJsonObject { put("value", v) })
            command.type == "devices.capabilities.range" && command.instance == "brightness" && v in 1..100 ->
                envelope("brightness", buildJsonObject { put("value", v) })
            command.type == "devices.capabilities.color_setting" && command.instance == "colorRgb" ->
                colorwc((v shr 16) and 255, (v shr 8) and 255, v and 255, 0)
            command.type == "devices.capabilities.color_setting" && command.instance == "colorTemperatureK" && v in 2000..9000 ->
                colorwc(0, 0, 0, v)
            else -> throw LumaException("This command or value is not supported by Govee's LAN API. Use cloud control for scenes and advanced capabilities.")
        }
    }

    private fun colorwc(r: Int, g: Int, b: Int, kelvin: Int) = envelope("colorwc", buildJsonObject {
        putJsonObject("color") { put("r", r); put("g", g); put("b", b) }
        put("colorTemInKelvin", kelvin)
    })

    // ---- Per-LED streaming (`razer`) and raw Bluetooth frames over Wi-Fi (`ptReal`), same bytes as GoveeLAN.swift ----

    private fun b64(bytes: ByteArray) = java.util.Base64.getEncoder().encodeToString(bytes)

    /** `BB 00 01 B1 01 0A`: the strip takes per-LED frames until disabled. */
    fun razerEnable() = envelope("razer", buildJsonObject { put("pt", "uwABsQEK") })
    /** `BB 00 01 B1 00 0B`: back to the light's own mode. */
    fun razerDisable() = envelope("razer", buildJsonObject { put("pt", "uwABsQAL") })

    /** `BB <lenHi> <lenLo> B0 01 <count> (R G B)* <xor>`, length counting the bytes after `B0`. */
    fun razerPayload(colors: List<Int>): ByteArray {
        if (colors.size !in 1..100 || colors.any { it !in 0..0xFFFFFF }) throw LumaException("A Razer frame requires 1–100 RGB colors.")
        val length = 2 + 3 * colors.size
        val bytes = ByteArray(7 + 3 * colors.size)
        bytes[0] = 0xBB.toByte(); bytes[1] = (length shr 8).toByte(); bytes[2] = length.toByte(); bytes[3] = 0xB0.toByte(); bytes[4] = 1; bytes[5] = colors.size.toByte()
        colors.forEachIndexed { i, c -> bytes[6 + 3 * i] = (c shr 16).toByte(); bytes[7 + 3 * i] = (c shr 8).toByte(); bytes[8 + 3 * i] = c.toByte() }
        bytes[bytes.size - 1] = GoveeBle.checksum(bytes, bytes.size - 1)
        return bytes
    }

    fun razerFrame(colors: List<Int>): ByteArray = envelope("razer", buildJsonObject { put("pt", b64(razerPayload(colors))) })

    /** Complete 20-byte Bluetooth frames, relayed by the light's Wi-Fi module. */
    fun ptReal(frames: List<ByteArray>): ByteArray {
        if (frames.isEmpty() || !frames.all(GoveeBle::isValidFrame)) throw LumaException("ptReal requires complete 20-byte frames with valid checksums.")
        return envelope("ptReal", buildJsonObject { put("command", kotlinx.serialization.json.JsonArray(frames.map { kotlinx.serialization.json.JsonPrimitive(b64(it)) })) })
    }

    fun parse(data: ByteArray, sourceIP: String): Received {
        if (data.size > 8192 || !isUnicastIPv4(sourceIP)) throw LumaException("Invalid LAN datagram.")
        val root = runCatching { LumaJson.parseToJsonElement(data.decodeToString()) }.getOrNull() ?: throw LumaException("Invalid LAN envelope.")
        val msg = root["msg"]
        val cmd = msg["cmd"].str
        val body = msg["data"]
        if (cmd == null || body == null) throw LumaException("Invalid LAN envelope.")
        return when (cmd) {
            "scan" -> {
                val ip = body["ip"].str
                val id = body["device"].str
                val sku = body["sku"].str
                if (ip != sourceIP || id.isNullOrEmpty() || id.length > 128 || sku.isNullOrEmpty() || sku.length > 32) throw LumaException("Invalid Govee discovery response.")
                Received.Discovery(LightDevice(id = id, sku = sku, name = "Govee $sku", ip = ip))
            }
            "devStatus" -> {
                val power = int(body["onOff"], 0..1)
                val brightness = int(body["brightness"], 0..100)
                val r = int(body["color"]["r"], 0..255)
                val g = int(body["color"]["g"], 0..255)
                val b = int(body["color"]["b"], 0..255)
                val k = int(body["colorTemInKelvin"], 0..9000)
                if (power == null || brightness == null || r == null || g == null || b == null || k == null || (k != 0 && k < 2000)) throw LumaException("Invalid Govee status response.")
                Received.DevStatus(Status(power == 1, brightness, (r shl 16) or (g shl 8) or b, k))
            }
            else -> throw LumaException("Unsupported LAN response.")
        }
    }

    private fun int(value: JsonElement?, range: IntRange): Int? {
        val n = value.num ?: return null
        if (!n.isFinite() || round(n) != n || n < range.first || n > range.last) return null
        return n.toInt()
    }
}

/** Round-trip times per address: a probe is timed from its first unanswered send to the next reply from that address. */
class RttTracker {
    private val sentAt = java.util.concurrent.ConcurrentHashMap<String, Long>()
    private val rtt = java.util.concurrent.ConcurrentHashMap<String, Double>()

    /** A newer probe replaces one unanswered for over a second (lost), not one still in flight. */
    fun sent(ip: String, nanos: Long) { sentAt.merge(ip, nanos) { old, new -> if (new - old > 1_000_000_000L) new else old } }

    /** Milliseconds for this reply, or null when nothing was waiting; [fallbackSentAt] times replies to a multicast scan. */
    fun received(ip: String, nanos: Long, fallbackSentAt: Long? = null): Double? {
        val start = sentAt.remove(ip) ?: fallbackSentAt ?: return null
        val ms = Math.round((nanos - start) / 100_000.0) / 10.0
        if (ms < 0 || ms > 5_000) return null
        rtt[ip] = ms
        return ms
    }

    operator fun get(ip: String): Double? = rtt[ip]
    val rttByIP: Map<String, Double> get() = HashMap(rtt)
    val medianRTTMs: Double? get() {
        val v = rtt.values.sorted()
        return if (v.isEmpty()) null else (v[(v.size - 1) / 2] + v[v.size / 2]) / 2
    }
    fun clear() { sentAt.clear(); rtt.clear() }
}

/**
 * UDP transport. A successful send is not a device acknowledgment; [controlConfirmed] waits for
 * the light to answer. The caller holds the Wi-Fi multicast lock; Android drops multicast replies without it.
 */
class GoveeLan(private val onDevice: (LightDevice) -> Unit, private val onError: (String) -> Unit) {
    private var socket: MulticastSocket? = null
    private val knownByIP = java.util.concurrent.ConcurrentHashMap<String, LightDevice>()
    private val rtt = RttTracker()
    private val heardAt = java.util.concurrent.ConcurrentHashMap<String, Long>()
    private val statusWaiters = java.util.concurrent.ConcurrentHashMap<String, kotlinx.coroutines.CompletableDeferred<LanPacket.Status>>()
    @Volatile private var scanSentAt: Long? = null

    val rttByIP: Map<String, Double> get() = rtt.rttByIP
    val medianRTTMs: Double? get() = rtt.medianRTTMs

    @Synchronized fun start() {
        if (socket != null) return
        val s = MulticastSocket(null as java.net.SocketAddress?).apply {
            reuseAddress = true
            broadcast = true
            bind(InetSocketAddress(LanPacket.LISTEN_PORT))
            @Suppress("DEPRECATION") joinGroup(InetAddress.getByName(LanPacket.MULTICAST))
            timeToLive = 1
        }
        socket = s
        thread(name = "luma-lan", isDaemon = true) { receive(s) }
    }

    /**
     * One scan, three ways: straight to every address that answered before (a 5–15 ms reconnect even
     * when the router drops multicast), to the multicast group, and to each interface's broadcast address.
     * Fails only when nothing could be sent.
     */
    fun discover(knownIPs: Collection<String> = emptyList()) {
        val broadcasts = interfaceBroadcasts() + "255.255.255.255"
        val peers = knownIPs.filter(LanPacket::isUnicastIPv4).toSortedSet() - broadcasts
        val packet = LanPacket.scan()
        var sent = false
        var lastError: Exception? = null
        scanSentAt = System.nanoTime()
        for (ip in peers + LanPacket.MULTICAST + broadcasts.sorted()) {
            // One unreachable interface or peer never breaks discovery.
            try { send(packet, ip, LanPacket.SCAN_PORT); if (ip in peers) rtt.sent(ip, System.nanoTime()); sent = true } catch (e: Exception) { lastError = e }
        }
        if (!sent) lastError?.let { throw it }
    }

    /** True when every address has answered since [sinceNanos]. */
    fun heardFromAll(ips: Collection<String>, sinceNanos: Long): Boolean = ips.all { (heardAt[it] ?: Long.MIN_VALUE) >= sinceNanos }

    /** A cached light, so a reply from its address keeps its name, room and capabilities. */
    fun registerKnown(device: LightDevice) { device.ip?.takeIf(LanPacket::isUnicastIPv4)?.let { knownByIP[it] = device } }

    fun requestStatus(device: LightDevice) {
        val ip = device.ip?.takeIf(LanPacket::isUnicastIPv4) ?: throw LumaException("This light has no valid LAN address.")
        knownByIP[ip] = device
        send(LanPacket.devStatus(), ip, LanPacket.CONTROL_PORT)
        rtt.sent(ip, System.nanoTime())
    }

    fun control(device: LightDevice, command: CapabilityCommand) = sendControl(device, LanPacket.control(command))

    /**
     * Sends the command, asks for status, and waits up to [timeoutMs] for the light to answer.
     * ponytail: an answer means the light is reachable; its reported state can lag the command by
     * about a second, so the state isn't compared. Compare it if a model turns up that answers but ignores commands.
     */
    suspend fun controlConfirmed(device: LightDevice, command: CapabilityCommand, timeoutMs: Long = CONFIRM_MS): Boolean {
        val ip = device.ip?.takeIf(LanPacket::isUnicastIPv4) ?: throw LumaException("This light has no discovered LAN address.")
        val waiter = kotlinx.coroutines.CompletableDeferred<LanPacket.Status>()
        statusWaiters[ip] = waiter
        try {
            sendControl(device, LanPacket.control(command))
            send(LanPacket.devStatus(), ip, LanPacket.CONTROL_PORT)
            rtt.sent(ip, System.nanoTime())
            return kotlinx.coroutines.withTimeoutOrNull(timeoutMs) { waiter.await() } != null
        } finally { statusWaiters.remove(ip, waiter) }
    }

    /** Per-LED mode on or off. Turn it off when streaming stops, or the strip stays on the last frame. */
    fun setRazerMode(device: LightDevice, enabled: Boolean) = sendControl(device, if (enabled) LanPacket.razerEnable() else LanPacket.razerDisable())
    /** One frame of per-LED colors (brightness baked into each color). */
    fun streamRazer(device: LightDevice, colors: List<Int>) = sendControl(device, LanPacket.razerFrame(colors))
    /** Raw Bluetooth frames through the light's Wi-Fi module. */
    fun sendRawFrames(device: LightDevice, frames: List<ByteArray>) = sendControl(device, LanPacket.ptReal(frames))

    private fun sendControl(device: LightDevice, packet: ByteArray) {
        val ip = device.ip?.takeIf(LanPacket::isUnicastIPv4) ?: throw LumaException("This light has no discovered LAN address.")
        knownByIP[ip] = device
        send(packet, ip, LanPacket.CONTROL_PORT)
    }

    @Synchronized fun stop() { socket?.close(); socket = null; knownByIP.clear(); rtt.clear(); heardAt.clear(); statusWaiters.clear() }

    companion object {
        /** How long a command waits for the light to answer before it counts as unconfirmed. */
        const val CONFIRM_MS = 200L

        /** One control datagram from a throwaway socket, for runs with no discovery listener (scheduled alarms). */
        fun sendOnce(device: LightDevice, command: CapabilityCommand) {
            val ip = device.lanAddress?.takeIf(LanPacket::isUnicastIPv4) ?: throw LumaException("This light has no discovered LAN address.")
            val packet = LanPacket.control(command)
            java.net.DatagramSocket().use { it.send(DatagramPacket(packet, packet.size, InetAddress.getByName(ip), LanPacket.CONTROL_PORT)) }
        }

        /** Per-LED mode off, from a throwaway socket: still goes out after the listener has closed (the app is going away). */
        fun razerOffOnce(device: LightDevice) {
            val ip = device.lanAddress?.takeIf(LanPacket::isUnicastIPv4) ?: return
            val packet = LanPacket.razerDisable()
            java.net.DatagramSocket().use { it.send(DatagramPacket(packet, packet.size, InetAddress.getByName(ip), LanPacket.CONTROL_PORT)) }
        }

        /** Broadcast addresses of every active non-loopback IPv4 interface. */
        fun interfaceBroadcasts(): Set<String> = runCatching {
            java.net.NetworkInterface.getNetworkInterfaces().asSequence()
                .filter { runCatching { it.isUp && !it.isLoopback }.getOrDefault(false) }
                .flatMap { it.interfaceAddresses.asSequence() }
                .mapNotNull { (it.broadcast as? java.net.Inet4Address)?.hostAddress }
                .toSet()
        }.getOrDefault(emptySet())
    }

    private fun send(data: ByteArray, ip: String, port: Int) {
        val s = socket ?: throw LumaException("Start LAN discovery first.")
        s.send(DatagramPacket(data, data.size, InetAddress.getByName(ip), port))
    }

    private fun receive(s: MulticastSocket) {
        val buffer = ByteArray(8193)
        while (!s.isClosed) {
            val packet = DatagramPacket(buffer, buffer.size)
            try { s.receive(packet) } catch (e: Exception) {
                if (!s.isClosed) onError("Could not receive Govee UDP packet: ${e.message}")
                // Drop the dead socket (unless stop/start already replaced it) so the next start() opens a new one.
                synchronized(this) { if (socket === s) { s.close(); socket = null } }
                return
            }
            if (packet.length !in 1..8192) continue
            val ip = packet.address.hostAddress ?: continue
            val received = runCatching { LanPacket.parse(packet.data.copyOf(packet.length), ip) }.getOrNull() ?: continue
            val now = System.nanoTime()
            heardAt[ip] = now
            // Only a discovery reply may be timed from the shared scan; a status reply needs its own probe.
            rtt.received(ip, now, scanSentAt.takeIf { received is LanPacket.Received.Discovery })
            val ms = rtt[ip]
            when (received) {
                is LanPacket.Received.Discovery -> {
                    val known = knownByIP[ip]?.takeIf { it.id.equals(received.device.id, ignoreCase = true) }
                    val light = (known ?: received.device).copy(ip = ip, lastKnownIP = ip, online = true, lastSeen = System.currentTimeMillis(), lanRTTMs = ms)
                    knownByIP[ip] = light
                    onDevice(light)
                    // Discovery alone carries no state; ask for it separately.
                    runCatching { send(LanPacket.devStatus(), ip, LanPacket.CONTROL_PORT); rtt.sent(ip, System.nanoTime()) }.onFailure { onError(it.message ?: "LAN error") }
                }
                is LanPacket.Received.DevStatus -> {
                    val st = received.status
                    statusWaiters.remove(ip)?.complete(st)
                    val light = knownByIP[ip]?.copy(power = st.power, brightness = st.brightness, rgb = st.rgb, colorTemperature = st.kelvin,
                        ip = ip, lastKnownIP = ip, online = true, lastSeen = System.currentTimeMillis(), lanRTTMs = ms) ?: continue
                    knownByIP[ip] = light
                    onDevice(light)
                }
            }
        }
    }
}
