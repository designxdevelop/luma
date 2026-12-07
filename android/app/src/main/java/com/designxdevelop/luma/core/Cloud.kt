package com.designxdevelop.luma.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import java.net.UnknownHostException

/**
 * Hands out Govee's pacing slots: 84 ms per account, 1 s per device, 2 s per repeated read.
 * A slot is reserved under a lock and the request then runs outside it, so requests overlap on the
 * wire. The highest [GoveeCloud.Priority] that is ready takes the next slot (first come first served
 * within a priority), and a light still inside its own second never holds up a different light.
 */
class CloudSlots(private val now: () -> Long = { System.nanoTime() / 1_000_000 }) {
    private class Waiter(val priority: Int, val seq: Long, val device: String?, val readKey: String?) { val wake = Channel<Unit>(Channel.CONFLATED) }

    private val lock = Any()
    private val waiters = ArrayList<Waiter>()
    private var seq = 0L
    private var nextAccount = 0L
    private val nextDevice = HashMap<String, Long>()
    private val nextRead = HashMap<String, Long>()

    val waiting: Int get() = synchronized(lock) { waiters.size }

    private fun ready(w: Waiter) = maxOf(nextAccount, w.device?.let(nextDevice::get) ?: 0L, w.readKey?.let(nextRead::get) ?: 0L)

    /** Suspends until this request owns a slot. */
    suspend fun acquire(priority: Int, device: String?, readKey: String?) {
        val me = synchronized(lock) { Waiter(priority, seq++, device, readKey).also { waiters += it } }
        try {
            while (true) {
                val wait = synchronized(lock) {
                    val t = now()
                    val best = waiters.filter { ready(it) <= t }.minWithOrNull(compareBy<Waiter>({ -it.priority }, { it.seq }))
                    when {
                        best === me -> {
                            nextAccount = t + ACCOUNT_MS
                            device?.let { nextDevice[it] = t + DEVICE_MS }
                            readKey?.let { nextRead[it] = t + READ_MS }
                            waiters -= me
                            0L
                        }
                        // Someone ahead owns this instant: nudge them, and look again once they have taken it.
                        best != null -> { best.wake.trySend(Unit); maxOf(1L, ready(me) - t, nextAccount - t) }
                        else -> maxOf(1L, ready(me) - t)
                    }
                }
                if (wait == 0L) return
                withTimeoutOrNull(wait) { me.wake.receive() }
            }
        } finally { synchronized(lock) { waiters -= me } }
    }

    /** Holds every request until [untilMs] (rate limited). */
    fun pauseAccount(untilMs: Long) = synchronized(lock) { nextAccount = maxOf(nextAccount, untilMs) }

    companion object { const val ACCOUNT_MS = 84L; const val DEVICE_MS = 1000L; const val READ_MS = 2000L }
}

/**
 * Govee's capability API (port of GoveeCloud.swift). Requests are paced by [CloudSlots] (84 ms per
 * account, 1 s per device, 2 s per repeated read, and Retry-After on 429) and then run concurrently.
 * Commands are never retried; reads get one retry after a transient transport failure.
 */
class GoveeCloud(apiKey: String, private val transport: Transport = HttpTransport) {
    data class Response(val status: Int, val body: ByteArray, val retryAfter: String? = null)
    fun interface Transport { fun send(method: String, url: String, headers: Map<String, String>, body: ByteArray?): Response }
    /** Who waits for whom: a tap ([CONTROL]) goes ahead of screen refreshes ([INTERACTIVE]) and bulk loading ([BACKGROUND]). */
    enum class Priority(val level: Int) { BACKGROUND(0), INTERACTIVE(1), CONTROL(2) }

    private val apiKey = apiKey.trim()
    private val slots = CloudSlots()
    private val active = java.util.concurrent.atomic.AtomicInteger()
    /** Requests on the wire right now. */
    val inFlight: Int get() = active.get()
    /** Requests waiting for a pacing slot. */
    val queued: Int get() = slots.waiting

    suspend fun devices(priority: Priority = Priority.INTERACTIVE): List<LightDevice> {
        val rows = request("user/devices", priority = priority)["data"].arr ?: throw LumaException("Govee returned an invalid device list.")
        return rows.map { row ->
            val id = row["device"].str
            val sku = row["sku"].str
            if (id == null || sku == null) throw LumaException("Govee returned a device without an ID or model.")
            val type = row["type"].str?.takeUnless { Readings.isLight(it) || it.length > 128 }
            LightDevice(id = id, sku = sku, name = row["deviceName"].str ?: sku, capabilities = row["capabilities"]?.let(::decodeCapabilities).orEmpty(), deviceType = type)
        }
    }

    /** State plus readable values with no dedicated control. None for offline devices. */
    suspend fun stateAndReadings(device: LightDevice, priority: Priority = Priority.INTERACTIVE): Pair<LightDevice, List<Readings.Reading>> {
        val payload = request("device/state", device, priority = priority)["payload"]
        val caps = payload["capabilities"].arr
        if (payload == null || caps == null) throw LumaException("Govee returned invalid device state.")
        validateIdentity(payload, device)
        var updated = device
        caps.firstOrNull { it["instance"].str == "online" }?.get("state")?.get("value")?.bool?.let { updated = updated.copy(online = it) }
        // Govee marks offline state as historical; don't present it as fresh.
        if (updated.online == false) return updated to emptyList()
        for (cap in caps) {
            val instance = cap["instance"].str ?: continue
            val v = cap["state"]["value"].num ?: continue
            if (!v.isFinite() || kotlin.math.round(v) != v || v < 0 || v > Int.MAX_VALUE) continue
            updated = when {
                instance == "powerSwitch" && v <= 1 -> updated.copy(power = v == 1.0)
                instance == "brightness" && v <= 100 -> updated.copy(brightness = v.toInt())
                instance == "colorRgb" && v <= 0xFFFFFF -> updated.copy(rgb = v.toInt())
                instance == "colorTemperatureK" -> updated.copy(colorTemperature = v.toInt())
                instance == DreamView.INSTANCE && v <= 1 -> updated.copy(dreamView = v == 1.0)
                else -> updated
            }
        }
        if (updated.online == true) updated = updated.copy(lastSeen = System.currentTimeMillis())
        return updated to Readings.parse(payload, device.capabilities)
    }

    suspend fun control(device: LightDevice, command: CapabilityCommand, priority: Priority = Priority.CONTROL) { request("device/control", device, command, priority) }

    suspend fun scenes(device: LightDevice, diy: Boolean, priority: Priority = Priority.BACKGROUND): List<Capability> {
        val payload = request(if (diy) "device/diy-scenes" else "device/scenes", device, priority = priority)["payload"] ?: throw LumaException("Govee returned invalid scene data.")
        validateIdentity(payload, device)
        payload["capabilities"]?.let { return decodeCapabilities(it) }
        val type = payload["type"].str
        val instance = payload["instance"].str
        val value = payload["value"]
        if (type != null && instance != null && value != null) {
            return listOf(Capability(type, instance, buildJsonObject {
                put("dataType", "ENUM")
                put("options", JsonArray(listOf(buildJsonObject { put("name", instance); put("value", value) })))
            }))
        }
        throw LumaException("Govee returned invalid scene capabilities.")
    }

    private fun decodeCapabilities(value: JsonElement): List<Capability> =
        (value.arr ?: throw LumaException("Govee returned invalid capabilities.")).map { row ->
            val type = row["type"].str
            val instance = row["instance"].str
            if (type == null || instance == null) throw LumaException("Govee returned an incomplete capability.")
            Capability(type, instance, row["parameters"])
        }

    private fun validateIdentity(payload: JsonElement, device: LightDevice) {
        payload["device"].str?.let { if (it != device.id) throw LumaException("Govee returned state for a different device.") }
        payload["sku"].str?.let { if (it != device.sku) throw LumaException("Govee returned a different device model.") }
    }

    private suspend fun request(path: String, device: LightDevice? = null, command: CapabilityCommand? = null, priority: Priority = Priority.INTERACTIVE): JsonElement =
        try { execute(path, device, command, priority) } catch (e: IOException) {
            if (command != null || !transient(e)) throw describe(e, path, 1)
            try { execute(path, device, command, priority) } catch (e2: IOException) { throw describe(e2, path, 2) }
        }

    private fun transient(e: IOException) = e is SocketTimeoutException || e is UnknownHostException || e is java.net.ConnectException || e is java.net.SocketException

    /** Names the step only: never the key, payload, device ID, or device name. */
    private fun describe(e: IOException, path: String, attempts: Int): LumaException {
        val step = when (path) { "user/devices" -> "listing devices"; "device/state" -> "reading light state"; "device/control" -> "sending a command"; else -> "reading scenes" }
        val reason = when (e) {
            is SocketTimeoutException -> "received no response for 20 seconds"
            is UnknownHostException -> "could not resolve openapi.api.govee.com"
            is java.net.ConnectException -> "could not connect to openapi.api.govee.com"
            is javax.net.ssl.SSLException -> "could not establish a trusted TLS connection (check VPN, proxy, or network filters)"
            else -> "failed"
        }
        val tries = if (attempts > 1) " after $attempts attempts" else ""
        val outcome = if (path == "device/control") " Govee may or may not have applied it; it was not retried." else ""
        return LumaException("Govee cloud $reason while $step$tries.$outcome LAN control is unaffected.")
    }

    private suspend fun execute(path: String, device: LightDevice?, command: CapabilityCommand?, priority: Priority): JsonElement {
        if (apiKey.isEmpty()) throw LumaException("Add your Govee API key in Settings first.")
        slots.acquire(priority.level, device?.id, if (command == null) path + ":" + (device?.id ?: "account") else null)

        val body = device?.let { d ->
            buildJsonObject {
                put("requestId", newId())
                putJsonObject("payload") {
                    put("sku", d.sku); put("device", d.id)
                    command?.let { c -> putJsonObject("capability") { put("type", c.type); put("instance", c.instance); put("value", c.value) } }
                }
            }.toString().toByteArray()
        }
        val headers = mapOf("Govee-API-Key" to apiKey, "Content-Type" to "application/json")
        // The slot is reserved; the request itself overlaps with others on the IO pool.
        val (status, data, retryAfter) = withContext(Dispatchers.IO) {
            active.incrementAndGet()
            try { transport.send(if (device != null) "POST" else "GET", "https://openapi.api.govee.com/router/api/v1/$path", headers, body) } finally { active.decrementAndGet() }
        }
        if (status == 429) slots.pauseAccount(now() + retryAfterMillis(retryAfter))
        if (status !in 200..299) throw when (status) {
            401, 403 -> LumaException("Govee rejected the API key (HTTP $status). Check your key in Settings.")
            429 -> LumaException("Govee's rate limit was reached. Requests are paused; try again later.")
            else -> LumaException("Govee request failed (HTTP $status).")
        }
        if (data.size > 8 * 1024 * 1024) throw LumaException("Govee response is too large.")
        val root = runCatching { LumaJson.parseToJsonElement(data.decodeToString()) }.getOrElse { throw LumaException("Govee returned invalid JSON.") }
        val code = root["code"].num
        if (code != 200.0) {
            if (code == 429.0) slots.pauseAccount(now() + 60_000)
            // Avoid echoing remote response text, which may include account details.
            throw LumaException("Govee rejected the request (${code?.toInt() ?: "missing code"}).")
        }
        return root
    }

    private fun now() = System.nanoTime() / 1_000_000

    companion object {
        /** Retry-After in seconds, clamped to 2…3600 like the Swift client; 60 s when absent or unreadable. */
        fun retryAfterMillis(header: String?): Long = ((header?.trim()?.toDoubleOrNull() ?: 60.0).coerceIn(2.0, 3600.0) * 1000).toLong()
    }

    /**
     * A 2xx body is read to the end and closed without `disconnect()`, which returns the TLS socket to
     * HttpURLConnection's keep-alive pool: the next command skips a 150–350 ms handshake. Only an
     * error status or an exception drops the connection.
     */
    object HttpTransport : Transport {
        override fun send(method: String, url: String, headers: Map<String, String>, body: ByteArray?): Response {
            val c = URL(url).openConnection() as HttpURLConnection
            var reusable = false
            try {
                c.requestMethod = method
                c.connectTimeout = 20_000; c.readTimeout = 20_000
                headers.forEach(c::setRequestProperty)
                if (body != null) { c.doOutput = true; c.outputStream.use { it.write(body) } }
                val status = c.responseCode
                val stream = if (status >= 400) c.errorStream else c.inputStream
                val response = Response(status, stream?.use { it.readBytes() } ?: ByteArray(0), c.getHeaderField("Retry-After"))
                reusable = status in 200..299
                return response
            } finally { if (!reusable) c.disconnect() }
        }
    }
}

