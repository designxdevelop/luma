package com.designxdevelop.luma

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.designxdevelop.luma.core.CapabilityCommand
import com.designxdevelop.luma.core.EffectLight
import com.designxdevelop.luma.core.LightDevice
import com.designxdevelop.luma.core.LightTarget
import com.designxdevelop.luma.core.LiveEffectConfig
import com.designxdevelop.luma.core.LiveEffectEngine
import com.designxdevelop.luma.core.LiveEffectPreset
import com.designxdevelop.luma.core.SceneStep
import com.designxdevelop.luma.core.SpatialMode
import com.designxdevelop.luma.core.StreamUpdate
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Runs one live effect: a frame every [FRAME_MS] to each light over Wi-Fi (per-LED frames for strips
 * that take them). It lives in the store, so an effect keeps running while you move around the app
 * and stops with the app. A manual change to a light takes that light out of the effect.
 */
class LiveEffectsController(private val store: HomeStore) {
    /** Read every frame, so speed, intensity and mode change a running effect at once. */
    var config by mutableStateOf(LiveEffectConfig())
    var running by mutableStateOf(false); private set
    var ids by mutableStateOf<List<String>>(emptyList()); private set
    private var strips = emptySet<String>()
    private var before = emptyList<SceneStep>()
    private var job: Job? = null

    companion object {
        /** ponytail: 10 frames a second, what a one-color light takes over LAN. Strips in per-LED mode can take 25+; split the loop if they should. */
        const val FRAME_MS = 100L
        /** ponytail: some firmware leaves per-LED mode after about a minute without the enable packet, so it's sent again this often. */
        const val RAZER_KEEPALIVE_MS = 20_000L
    }

    /** Why this light can't run an effect, or null. */
    fun issue(d: LightDevice): String? = when {
        !d.isLight || !d.supports("colorRgb") -> "No color control"
        d.online == false -> "Offline"
        store.demo || d.isDemo -> null
        d.lanAddress == null -> "Needs LAN control on this Wi-Fi"
        else -> null
    }

    fun start(lights: Collection<String>, config: LiveEffectConfig = this.config) {
        val targets = store.devices.filter { it.id in lights && issue(it) == null }
        if (targets.isEmpty()) { store.message = "Live effects need color lights on this Wi-Fi with LAN control turned on."; return }
        // Changing effect mid-run keeps the look from before the first one, so Stop still puts the room back.
        val kept = before.takeIf { running }
        stop(restore = false)
        this.config = config.clamped()
        ids = targets.map { it.id }
        store.transitions.yieldTo(ids)
        before = (kept.orEmpty().filter { it.deviceID in ids } + store.snapshotSteps(ids.filter { id -> kept.orEmpty().none { it.deviceID == id } }))
        store.perform(CapabilityCommand.power(true), targets.filter { it.power != true }.map { it.id }, manual = false)
        strips = targets.filter { it.supportsMultiZoneLAN }.map { it.id }.toSet()
        store.razerMode(strips, true)
        running = true
        store.log("${this.config.preset.title} started on ${ids.size} ${if (ids.size == 1) "light" else "lights"}.")
        job = store.engineScope.launch {
            val started = System.nanoTime()
            var enabledAt = started
            val sent = HashMap<String, LightTarget>()
            while (isActive) {
                val now = System.nanoTime()
                if ((now - enabledAt) / 1_000_000 >= RAZER_KEEPALIVE_MS) { store.razerMode(strips, true); enabledAt = now }
                val pins = store.floorPlans.flatMap { it.pins }.associate { it.deviceID to it.x }
                val leds = store.devices.filter { it.id in strips }.associate { it.id to it.razerLedCount }
                val frames = LiveEffectEngine.frame(this@LiveEffectsController.config, (now - started) / 1e9, LiveEffectEngine.layout(ids, this@LiveEffectsController.config.mode, pins, leds))
                for ((id, f) in frames) {
                    if (id in strips && f.leds.isNotEmpty()) { store.razerFrame(id, f.leds); continue }
                    val target = LightTarget(f.rgb, f.brightness)
                    val last = sent.put(id, target)
                    if (last != target) store.streamUpdate(StreamUpdate(id, target, last?.rgb != target.rgb, last?.brightness != target.brightness))
                }
                delay(FRAME_MS)
            }
        }
    }

    /** Stops, takes strips out of per-LED mode, and (with [restore]) puts every light back the way it was. */
    fun stop(restore: Boolean = true) {
        if (!running) return
        job?.cancel(); job = null; running = false
        store.razerMode(strips, false)
        val steps = before.filter { it.deviceID in ids }
        ids = emptyList(); strips = emptySet(); before = emptyList()
        if (restore) store.restore(steps)
    }

    /** A person changed these lights: they leave the effect and keep what they were just given. */
    fun yieldTo(touched: Collection<String>) {
        if (!running) return
        val gone = ids.filter { it in touched }
        if (gone.isEmpty()) return
        store.razerMode(gone.filter { it in strips }, false)
        ids = ids - gone.toSet(); strips = strips - gone.toSet()
        if (ids.isEmpty()) stop(restore = false)
    }
}

/** The effect as a strip would show it, moving. */
@Composable
fun EffectPreview(config: LiveEffectConfig, modifier: Modifier = Modifier) {
    val seconds by produceState(0.0) { val start = withFrameNanos { it }; while (true) withFrameNanos { value = (it - start) / 1e9 } }
    Canvas(modifier.clip(RoundedCornerShape(18.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh).semantics { contentDescription = "${config.preset.title} preview" }) {
        val leds = LiveEffectEngine.frame(config, seconds, listOf(EffectLight("preview", 0.5, 32))).getValue("preview").leds
        drawRect(Brush.horizontalGradient(leds.map(::rgbColor)))
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun LiveEffectsScreen(store: HomeStore, onClose: () -> Unit) {
    val fx = store.effects
    val config = fx.config
    val lights = store.devices.filter { it.isLight }
    var chosen by remember { mutableStateOf(if (fx.running) fx.ids.toSet() else lights.filter { fx.issue(it) == null }.map { it.id }.toSet()) }
    Dialog(onClose, DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.verticalScroll(rememberScrollState()).padding(20.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Live Effects", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                    TextButton(onClose) { Text("Done") }
                }
                EffectPreview(config, Modifier.fillMaxWidth().height(96.dp))
                Text("Luma animates these itself, ten frames a second over your Wi-Fi. Nothing goes through Govee cloud, and strips with per-LED control show the movement along their length.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    LiveEffectPreset.entries.forEach { p -> FilterChip(config.preset == p, { fx.config = config.copy(preset = p) }, { Text(p.title) }) }
                }
                if (config.preset == LiveEffectPreset.CustomPalette) {
                    val palette = config.customPalette.ifEmpty { config.preset.palette }
                    Text("Your colors, in order. Tap to add or remove (2 to 8).", style = MaterialTheme.typography.labelLarge)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        ColorPresets.forEach { (name, rgb) ->
                            val on = rgb in palette
                            Box(Modifier.size(40.dp).clip(CircleShape).background(rgbColor(rgb).copy(alpha = if (on) 1f else 0.25f))
                                .clickable(onClickLabel = if (on) "Remove $name" else "Add $name") {
                                    val next = if (on) palette - rgb else palette + rgb
                                    if (next.size in 2..8) fx.config = config.copy(customPalette = next)
                                }.semantics { contentDescription = name + if (on) ", in the palette" else "" })
                        }
                    }
                }
                Text("Movement", style = MaterialTheme.typography.labelLarge)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    SpatialMode.entries.forEach { m -> FilterChip(config.mode == m, { fx.config = config.copy(mode = m) }, { Text(m.title) }) }
                }
                Text(config.mode.detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text("Speed ${"%.1f".format(config.speed)}×", style = MaterialTheme.typography.labelLarge)
                Slider(config.speed.toFloat(), { fx.config = config.copy(speed = it.toDouble()) }, valueRange = 0.2f..3f)
                Text("Depth ${(config.intensity * 100).toInt()}%", style = MaterialTheme.typography.labelLarge)
                Slider(config.intensity.toFloat(), { fx.config = config.copy(intensity = it.toDouble()) }, valueRange = 0f..1f)
                Text("Brightness up to ${config.brightnessCap}%", style = MaterialTheme.typography.labelLarge)
                Slider(config.brightnessCap.toFloat(), { fx.config = config.copy(brightnessCap = it.toInt()) }, valueRange = 1f..100f)
                Text("Lights", style = MaterialTheme.typography.labelLarge)
                if (lights.isEmpty()) Text("No lights yet.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                lights.forEach { d ->
                    val issue = fx.issue(d)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(d.id in chosen && issue == null, { on -> chosen = if (on) chosen + d.id else chosen - d.id }, enabled = issue == null && !fx.running)
                        Column(Modifier.weight(1f).padding(start = 4.dp)) {
                            Text(d.displayName)
                            Text(issue ?: if (d.supportsMultiZoneLAN) "${d.room} · per-LED, ${d.razerLedCount} LEDs" else d.room, style = MaterialTheme.typography.bodySmall,
                                color = if (issue != null) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
                val count = lights.count { it.id in chosen && fx.issue(it) == null }
                if (fx.running) {
                    Button({ fx.stop() }, Modifier.fillMaxWidth().height(48.dp)) { Text("Stop and put lights back") }
                    OutlinedButton({ fx.stop(restore = false) }, Modifier.fillMaxWidth().height(48.dp)) { Text("Stop and keep this look") }
                } else Button({ fx.start(chosen) }, Modifier.fillMaxWidth().height(48.dp), enabled = count > 0) { Text("Start on $count ${if (count == 1) "light" else "lights"}") }
                Text("Lights that are off are turned on for the effect. Changing a light by hand takes it out of the effect. Effects run while Luma is open.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}
