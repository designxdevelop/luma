package com.designxdevelop.luma

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.designxdevelop.luma.core.CapabilityCommand
import com.designxdevelop.luma.core.CircadianCurve
import com.designxdevelop.luma.core.CircadianEngine
import com.designxdevelop.luma.core.CircadianSettings
import com.designxdevelop.luma.core.CircadianTarget
import com.designxdevelop.luma.core.LightDevice
import com.designxdevelop.luma.core.LumaJson
import com.designxdevelop.luma.core.num
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.time.ZonedDateTime

/**
 * Adaptive daylight: once a minute, lights that are on in the chosen rooms move to the curve's white
 * (and brightness, if asked). Changing a light by hand pauses it until it's switched off and on, or resumed.
 * ponytail: runs while Luma is open. A WorkManager job would carry it through the night; that's a new dependency.
 */
class CircadianController(private val store: HomeStore) {
    data class Clock(val minute: Double, val sunrise: Int, val sunset: Int)

    var settings by mutableStateOf(CircadianSettings()); private set
    /** Lights a person took over. */
    val paused = mutableStateMapOf<String, Boolean>()
    private val sent = HashMap<String, CircadianTarget>()
    private var job: Job? = null

    fun load() {
        settings = store.pref("circadian")?.let { runCatching { LumaJson.decodeFromString(CircadianSettings.serializer(), it) }.getOrNull() } ?: CircadianSettings()
        // Not at once: at launch nothing has answered yet, and saved state may be hours old.
        restart(after = 5_000)
    }

    fun update(next: CircadianSettings) {
        // Turning it on with no rooms chosen means every room.
        settings = if (next.enabled && !settings.enabled && next.rooms.isEmpty()) next.copy(rooms = store.rooms.map { it.first }) else next
        store.setPref("circadian", LumaJson.encodeToString(CircadianSettings.serializer(), settings))
        sent.clear()
        restart()
    }

    fun clock(at: ZonedDateTime = ZonedDateTime.now()): Clock {
        val offset = if (at.zone.rules.isDaylightSavings(at.toInstant())) 60 else 0
        val (rise, set) = CircadianEngine.solarTimes(at.dayOfYear, settings.latitude, offset)
        return Clock(at.hour * 60 + at.minute + at.second / 60.0, rise, set)
    }

    fun follows(d: LightDevice) = d.isLight && d.supports("colorTemperatureK") && d.room in settings.rooms

    private fun restart(after: Long = 0) {
        job?.cancel(); job = null
        if (!settings.enabled) { paused.clear(); return }
        job = store.engineScope.launch { delay(after); while (isActive) { tick(); delay(60_000) } }
    }

    private fun tick() {
        if (!settings.enabled) return
        val c = clock()
        val target = CircadianEngine.target(settings, c.minute, c.sunrise, c.sunset)
        for (d in store.devices) {
            if (!follows(d)) continue
            // Off lights are left alone and get the curve fresh when they come back on.
            if (d.power != true || d.online == false) { sent.remove(d.id); continue }
            if (d.id in paused || d.id in store.effects.ids || store.transitions.active(d.id)) continue
            if (!CircadianEngine.differs(sent[d.id], target, settings.adjustBrightness)) continue
            store.perform(CapabilityCommand.kelvin(target.kelvin.coerceIn(store.kelvinRange(d))), listOf(d.id), manual = false)
            if (settings.adjustBrightness && d.supports("brightness")) store.perform(CapabilityCommand.brightness(target.brightness), listOf(d.id), manual = false)
            sent[d.id] = target
        }
    }

    /** A person's change: color, brightness or a scene pauses those lights; switching one off or on hands it back. */
    fun touched(command: CapabilityCommand, ids: Collection<String>) {
        if (!settings.enabled) return
        when (CircadianEngine.pausesOn(command)) {
            true -> ids.forEach { paused[it] = true }
            false -> {
                ids.forEach { paused.remove(it); sent.remove(it) }
                // Just switched on: don't make it wait up to a minute for its white.
                if (command.value.num?.toInt() == 1) store.engineScope.launch { delay(400); tick() }
            }
            null -> Unit
        }
    }

    fun resume(ids: Collection<String>) { ids.forEach { paused.remove(it); sent.remove(it) }; tick() }
}

/** The day's white temperature as bars in their own color, bar height by brightness, with sunrise, sunset and now marked. */
@Composable
private fun DayCurve(settings: CircadianSettings, clock: CircadianController.Clock, modifier: Modifier) {
    val curve = CircadianEngine.curve(settings, clock.sunrise, clock.sunset, 72)
    val marker = MaterialTheme.colorScheme.onSurface
    val track = MaterialTheme.colorScheme.surfaceContainerHigh
    val sun = MaterialTheme.colorScheme.secondary
    Canvas(modifier.semantics { contentDescription = "White temperature through the day. Sunrise ${clockText(clock.sunrise)}, sunset ${clockText(clock.sunset)}." }) {
        val slot = size.width / curve.size
        curve.forEachIndexed { i, t ->
            val h = size.height * (0.18f + 0.82f * t.brightness / 100f)
            drawRoundRect(track, Offset(i * slot + slot * 0.15f, 0f), Size(slot * 0.7f, size.height), CornerRadius(slot * 0.35f))
            drawRoundRect(kelvinColor(t.kelvin), Offset(i * slot + slot * 0.15f, size.height - h), Size(slot * 0.7f, h), CornerRadius(slot * 0.35f))
        }
        for (m in listOf(clock.sunrise, clock.sunset)) {
            val x = size.width * m / CircadianEngine.DAY
            drawCircle(sun, 4.dp.toPx(), Offset(x, 6.dp.toPx()))
        }
        val x = (size.width * clock.minute / CircadianEngine.DAY).toFloat()
        drawRoundRect(marker, Offset(x - 1.5.dp.toPx(), 0f), Size(3.dp.toPx(), size.height), CornerRadius(1.5.dp.toPx()))
    }
}

private fun clockText(minute: Int) = "%d:%02d".format(minute / 60, minute % 60)

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun CircadianScreen(store: HomeStore, onClose: () -> Unit) {
    val c = store.circadian
    val s = c.settings
    val clock by produceState(c.clock(), s) { while (true) { value = c.clock(); delay(30_000) } }
    val now = CircadianEngine.target(s, clock.minute, clock.sunrise, clock.sunset)
    Dialog(onClose, DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.verticalScroll(rememberScrollState()).padding(20.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Adaptive Daylight", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                    TextButton(onClose) { Text("Done") }
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("%,d K".format(now.kelvin), style = MaterialTheme.typography.displaySmall, fontWeight = FontWeight.Bold)
                        Text("Right now" + (if (s.adjustBrightness) " · ${now.brightness}%" else "") + " · sunrise ${clockText(clock.sunrise)}, sunset ${clockText(clock.sunset)}",
                            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Switch(s.enabled, { c.update(s.copy(enabled = it)) }, Modifier.semantics { contentDescription = "Adaptive Daylight" })
                }
                DayCurve(s, clock, Modifier.fillMaxWidth().height(132.dp))
                Row { listOf("12 am", "6 am", "Noon", "6 pm").forEach { Text(it, Modifier.weight(1f), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant) } }
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    CircadianCurve.entries.forEach { curve -> FilterChip(s.curve == curve, { c.update(s.copy(curve = curve)) }, { Text(curve.title) }) }
                }
                Text(s.curve.detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (s.curve == CircadianCurve.Custom) s.custom.sortedBy { it.minute }.forEach { p ->
                    Text("${clockText(p.minute)} · ${"%,d K".format(p.kelvin)}", style = MaterialTheme.typography.labelLarge)
                    Slider(p.kelvin.toFloat(), { v -> c.update(s.copy(custom = s.custom.map { if (it === p) it.copy(kelvin = (v / 100).toInt() * 100) else it })) }, valueRange = 2000f..6500f)
                }
                SettingRowCompact("Also set brightness", "Dim in the evening, full at midday. Off: only the white changes.") {
                    Switch(s.adjustBrightness, { c.update(s.copy(adjustBrightness = it)) }, Modifier.semantics { contentDescription = "Also set brightness" })
                }
                Text("Latitude ${"%.0f".format(kotlin.math.abs(s.latitude))}° ${if (s.latitude >= 0) "N" else "S"}", style = MaterialTheme.typography.labelLarge)
                Slider(s.latitude.toFloat(), { c.update(s.copy(latitude = Math.round(it).toDouble())) }, valueRange = -65f..65f)
                Text("Sets how long your days are through the year. Luma doesn't read your location.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text("Rooms", style = MaterialTheme.typography.labelLarge)
                store.rooms.forEach { (room, devices) ->
                    val whites = devices.filter { it.isLight && it.supports("colorTemperatureK") }
                    if (whites.isEmpty()) return@forEach
                    val held = whites.filter { it.id in c.paused }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(room)
                            Text("${whites.size} ${if (whites.size == 1) "light" else "lights"}" + if (held.isNotEmpty() && room in s.rooms) " · ${held.size} paused by a manual change" else "",
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (held.isNotEmpty() && room in s.rooms) TextButton({ c.resume(held.map { it.id }) }) { Text("Resume") }
                        Switch(room in s.rooms, { on -> c.update(s.copy(rooms = if (on) s.rooms + room else s.rooms - room)) }, Modifier.semantics { contentDescription = "$room follows daylight" })
                    }
                }
                Text("Lights that are on move with the curve about once a minute. Lights that are off stay off. Changing a light's color or brightness pauses it until you switch it off and on, or tap Resume. Runs while Luma is open.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}
