package com.designxdevelop.luma

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.heightIn
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import com.designxdevelop.luma.core.CapabilityCommand
import com.designxdevelop.luma.core.DreamView
import com.designxdevelop.luma.core.LightDevice
import com.designxdevelop.luma.core.SceneKind
import com.designxdevelop.luma.core.SceneLibrary
import com.designxdevelop.luma.core.SegmentPaint
import com.designxdevelop.luma.core.LightScene
import com.designxdevelop.luma.core.SceneStep
import com.designxdevelop.luma.core.GradientPreset
import com.designxdevelop.luma.core.SpatialGradient
import androidx.compose.foundation.horizontalScroll

val ColorPresets = listOf("Red" to 0xFF3B30, "Orange" to 0xFF9500, "Yellow" to 0xFFD60A, "Green" to 0x34C759, "Teal" to 0x00C7BE, "Blue" to 0x0A84FF, "Purple" to 0xAF52DE, "Pink" to 0xFF2D95)
val WhitePresets = listOf("Warm" to 2700, "Neutral" to 4000, "Daylight" to 6500)

fun rgbColor(rgb: Int) = Color(0xFF000000 or rgb.toLong())

/** Approximate white-point color for a kelvin value, for tile tint only. */
fun kelvinColor(k: Int): Color { val t = ((k - 2000) / 7000f).coerceIn(0f, 1f); return Color(1f, 0.72f + 0.25f * t, 0.45f + 0.55f * t) }

fun lightColor(d: LightDevice): Color = d.colorTemperature?.takeIf { it > 0 }?.let(::kelvinColor) ?: rgbColor(d.rgb ?: 0xFFAA66)

/** Friendly name for a color: nearest preset ("Amber"-style names come from the preset list). */
fun colorName(d: LightDevice): String {
    if (d.hasPalette) return "Gradient"
    d.colorTemperature?.takeIf { it > 0 }?.let { return "%,d K".format(it) }
    val rgb = d.rgb ?: return ""
    fun dist(a: Int, b: Int) = listOf(16, 8, 0).sumOf { s -> val x = (a shr s and 255) - (b shr s and 255); x * x }
    return (ColorPresets + listOf("Warm" to 0xFFB66A, "Lavender" to 0xCA8BFF, "Aqua" to 0x89CBD2, "Periwinkle" to 0x7FA8FF, "Amber" to 0xFFAE64)).minBy { dist(it.second, rgb) }.first
}

fun statusLine(d: LightDevice): String = when {
    d.online == false -> "Offline"
    d.power != true -> "Off"
    else -> listOfNotNull(d.brightness?.let { "$it%" }, colorName(d).ifEmpty { null }).joinToString(" · ").ifEmpty { "On" }
}

private val skuLike = Regex("^(Govee )?H[0-9A-Z]{4}(_[0-9A-F]{2,4})?$")

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen(store: HomeStore, modifier: Modifier) {
    var sheetFor by remember { mutableStateOf<String?>(null) }
    var adjustRoom by remember { mutableStateOf<String?>(null) }
    var renaming by remember { mutableStateOf<LightDevice?>(null) }
    var moving by remember { mutableStateOf<LightDevice?>(null) }
    val on = store.devices.count { it.isLight && it.power == true }
    var planMode by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf(false) }
    var quick by remember { mutableStateOf(false) }
    var effectsScreen by remember { mutableStateOf(false) }
    var daylightScreen by remember { mutableStateOf(false) }
    var more by remember { mutableStateOf(false) }
    // The lights that are on wash the top of the page in their colors.
    val glow = store.devices.filter { it.isLight && it.isLit }.flatMap { d -> if (d.hasPalette) lookColors(d).filterIndexed { i, _ -> i % 5 == 0 } else listOf(lightColor(d)) }
    Box(modifier.fillMaxSize()) {
    AmbientGlow(glow, Modifier.fillMaxWidth().height(380.dp))
    LazyColumn(Modifier.fillMaxSize()) {
        item {
            Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 12.dp, top = 20.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text("Home", style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold)
                    Text(if (store.devices.isEmpty()) "No lights yet" else "$on of ${store.devices.count { it.isLight }} on", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                IconButton({ quick = true }) { Icon(Icons.Outlined.Search, "Quick command") }
                Box {
                    IconButton({ more = true }) { Icon(Icons.Outlined.MoreVert, "More") }
                    DropdownMenu(more, { more = false }) {
                        DropdownMenuItem({ Text("Live Effects") }, { more = false; effectsScreen = true })
                        DropdownMenuItem({ Text("Adaptive Daylight") }, { more = false; daylightScreen = true })
                        DropdownMenuItem({ Text("All on") }, { more = false; store.allOn() })
                    }
                }
                TextButton(store::allOff, enabled = on > 0) { Text("All off") }
            }
        }
        if (store.demo) item { Banner("Demo home: sample lights. Nothing real is controlled.") }
        if (store.transitions.runs.isNotEmpty()) item { TransitionBanners(store) }
        if (store.effects.running) item {
            val fx = store.effects
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp).background(MaterialTheme.colorScheme.surfaceContainer, RoundedCornerShape(20.dp)).padding(start = 16.dp, end = 6.dp, top = 6.dp, bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically) {
                EffectPreview(fx.config, Modifier.width(44.dp).height(28.dp))
                Column(Modifier.weight(1f).padding(start = 12.dp)) {
                    Text(fx.config.preset.title, fontWeight = FontWeight.SemiBold)
                    Text("Live effect · ${fx.ids.size} ${if (fx.ids.size == 1) "light" else "lights"}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                TextButton({ effectsScreen = true }) { Text("Adjust") }
                TextButton({ fx.stop() }) { Text("Stop") }
            }
        }
        if (store.devices.isNotEmpty()) item {
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 6.dp)) {
                listOf("Rooms", "Plan").forEachIndexed { i, label -> SegmentedButton((i == 1) == planMode, { planMode = i == 1 }, SegmentedButtonDefaults.itemShape(i, 2)) { Text(label) } }
            }
        }
        if (planMode) item { FloorPlanView(store) { sheetFor = it } }
        if (store.loading) item { LinearProgressIndicator(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp)) }
        if (store.devices.isEmpty()) item {
            Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("Looking for lights…", style = MaterialTheme.typography.titleMedium)
                Text("Luma checks Govee cloud and this Wi-Fi network. Lights need LAN Control turned on in Govee Home to be found locally.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                OutlinedButton(store::refresh) { Text("Scan again") }
            }
        }
        if (!planMode) items(store.rooms, key = { it.first }) { (room, lights) ->
            val roomLights = lights.filter { it.isLight }
            Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(room, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                    val lit = roomLights.filter { it.isLit }
                    if (lit.isNotEmpty()) LookStrip(if (lit.size == 1) lookColors(lit[0]) else lit.map(::lightColor), 1f, Modifier.padding(start = 10.dp).width(44.dp), height = 6.dp)
                    Spacer(Modifier.weight(1f))
                    TextButton({ adjustRoom = room }) { Text("Adjust") }
                    Switch(roomLights.any { it.power == true }, { v -> store.perform(CapabilityCommand.power(v), roomLights.map { it.id }) },
                        Modifier.semantics { contentDescription = "$room power" })
                }
                FlowRow(Modifier.padding(top = 6.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(12.dp), maxItemsInEachRow = 2) {
                    lights.forEach { d ->
                        LightTile(d, Modifier.weight(1f), onToggle = { store.togglePower(d) }, onOpen = { sheetFor = d.id },
                            onRename = { renaming = d }, onMove = { moving = d })
                    }
                    if (lights.size % 2 == 1) Spacer(Modifier.weight(1f))
                }
            }
        }
        item { Spacer(Modifier.height(16.dp)) }
    }
    }
    if (quick) QuickCommandSheet(store) { quick = false }
    if (effectsScreen) LiveEffectsScreen(store) { effectsScreen = false }
    if (daylightScreen) CircadianScreen(store) { daylightScreen = false }
    sheetFor?.let { id -> store.devices.firstOrNull { it.id == id }?.let { LightSheet(store, it, onRename = { renaming = it }, onDismiss = { sheetFor = null }) } }
    adjustRoom?.let { room -> RoomAdjustSheet(store, room) { adjustRoom = null } }
    renaming?.let { d -> RenameDialog(d, onSave = { store.rename(d.id, it) }, onDismiss = { renaming = null }) }
    moving?.let { d -> MoveDialog(d, store.rooms.map { it.first }, onMove = { store.moveToRoom(d.id, it) }, onDismiss = { moving = null }) }
}

@Composable
fun Banner(text: String) {
    Text(text, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.secondary,
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)
            .background(MaterialTheme.colorScheme.secondary.copy(alpha = 0.12f), RoundedCornerShape(12.dp)).padding(12.dp))
}

/** A light tinted with its own colors (LightTile in LightsView.swift). Tap switches it; › opens its controls. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun LightTile(d: LightDevice, modifier: Modifier, onToggle: () -> Unit, onOpen: () -> Unit, onRename: () -> Unit, onMove: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    val lit = d.isLit
    val colors = lookColors(d)
    val shape = RoundedCornerShape(20.dp)
    val surface = MaterialTheme.colorScheme.surfaceContainer
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed) 0.95f else 1f, spring(dampingRatio = 0.45f), label = "press")
    val glow by animateFloatAsState(if (lit) 1f else 0f, label = "lit")
    val haptics = LocalHapticFeedback.current
    Box(modifier.graphicsLayer { scaleX = scale; scaleY = scale }) {
        Column(
            Modifier.fillMaxWidth().heightIn(min = 148.dp)
                .shadow(if (lit) 14.dp else 0.dp, shape, ambientColor = colors[colors.size / 2], spotColor = colors[colors.size / 2])
                .clip(shape).background(surface)
                .drawBehind {
                    if (glow > 0f) {
                        drawRect(Brush.linearGradient(colors), alpha = 0.5f * glow)
                        // Fades to the card so the name and state stay readable over any color.
                        drawRect(Brush.verticalGradient(listOf(Color.Transparent, surface.copy(alpha = 0.78f))), alpha = glow)
                    }
                }
                .border(1.dp, if (lit) Brush.linearGradient(colors.map { it.copy(alpha = 0.6f) }) else SolidColor(MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.5f)), shape)
                .combinedClickable(interaction, LocalIndication.current, onClickLabel = "Toggle power", onLongClick = { menu = true }) {
                    haptics.performHapticFeedback(if (lit) HapticFeedbackType.ToggleOff else HapticFeedbackType.ToggleOn); onToggle()
                }
                .semantics { contentDescription = "${d.displayName}, ${statusLine(d)}" }
                .padding(start = 14.dp, top = 8.dp, bottom = 14.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                LightOrb(d)
                Spacer(Modifier.weight(1f))
                IconButton(onOpen) { Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, "Open ${d.displayName} controls") }
            }
            Spacer(Modifier.weight(1f).heightIn(min = 10.dp))
            Text(d.displayName, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(end = 14.dp))
            Row(Modifier.padding(end = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(statusLine(d), Modifier.weight(1f), style = MaterialTheme.typography.bodySmall, maxLines = 1,
                    color = if (d.online == false) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
                if (d.customName == null && skuLike.matches(d.name)) Text("Name it", color = MaterialTheme.colorScheme.secondary, style = MaterialTheme.typography.labelMedium,
                    modifier = Modifier.clip(CircleShape).clickable(onClick = onRename).background(MaterialTheme.colorScheme.secondary.copy(alpha = 0.12f)).padding(horizontal = 10.dp, vertical = 4.dp))
            }
            // The light itself in miniature: its colors, as long as it is bright.
            LookStrip(colors, if (lit) (d.brightness ?: 100) / 100f else 0f, Modifier.fillMaxWidth().padding(top = 10.dp, end = 14.dp))
        }
        DropdownMenu(menu, { menu = false }) {
            DropdownMenuItem({ Text("Controls…") }, { menu = false; onOpen() })
            DropdownMenuItem({ Text("Rename…") }, { menu = false; onRename() })
            DropdownMenuItem({ Text("Move to room…") }, { menu = false; onMove() })
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun LightSheet(store: HomeStore, d: LightDevice, onRename: (LightDevice) -> Unit, onDismiss: () -> Unit) {
    var effects by remember { mutableStateOf(false) }
    var saveLook by remember { mutableStateOf(false) }
    var mode by remember(d.id) { mutableStateOf(if ((d.colorTemperature ?: 0) > 0) 1 else 0) }
    ModalBottomSheet(onDismiss) {
        Box {
        // The sheet is lit by the light it controls.
        AmbientGlow(if (d.isLit) lookColors(d).let { c -> c.filterIndexed { i, _ -> i % maxOf(1, c.size / 5) == 0 } } else emptyList(), Modifier.fillMaxWidth().height(260.dp))
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                LightOrb(d, 56.dp)
                Row(Modifier.weight(1f).padding(start = 10.dp).height(48.dp).clickable { onRename(d) }, verticalAlignment = Alignment.CenterVertically) {
                    Text(d.displayName, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Icon(Icons.Outlined.Edit, "Rename", Modifier.padding(start = 8.dp).size(18.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                if (d.supports("powerSwitch")) Switch(d.power == true, { store.perform(CapabilityCommand.power(it), listOf(d.id)) }, Modifier.semantics { contentDescription = "Power" })
            }
            Text("${d.room} · ${statusLine(d)}", color = MaterialTheme.colorScheme.onSurfaceVariant)
            if (d.supports("brightness")) {
                var b by remember(d.id, d.brightness) { mutableFloatStateOf((d.brightness ?: 50).toFloat()) }
                GlowBar(b, 1f..100f, lookColors(d), "Brightness", { b = it; store.streamManualBrightness(it.toInt(), listOf(d.id)) }, { store.perform(CapabilityCommand.brightness(b.toInt()), listOf(d.id)) }) {
                    Text("Brightness", Modifier.weight(1f), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                    Text("${b.toInt()}%", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                }
            }
            val color = d.supports("colorRgb")
            val white = d.supports("colorTemperatureK")
            if (color && white) SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                listOf("Color", "White").forEachIndexed { i, label -> SegmentedButton(mode == i, { mode = i }, SegmentedButtonDefaults.itemShape(i, 2)) { Text(label) } }
            }
            if (color && (mode == 0 || !white)) ColorPicker(d, onStream = { store.streamManualRGB(it, listOf(d.id)) }) { store.perform(CapabilityCommand.rgb(it), listOf(d.id)) }
            if (white && (mode == 1 || !color)) WhitePicker(d.colorTemperature, store.kelvinRange(d), onStream = { store.streamManualKelvin(it, listOf(d.id)) }) { store.setKelvin(it, listOf(d.id)) }
            if (d.supports("brightness")) TransitionActions(store, listOf(d.id), onDismiss)
            HorizontalDivider()
            SegmentPaint.all(d).takeIf { it.isNotEmpty() }?.let { SegmentPainter(store, d, it); HorizontalDivider() }
            if (SceneLibrary.advertisesScenes(d)) SettingRowCompact("Effects", "${SceneLibrary.options(d).size} Govee scenes") { TextButton({ effects = true; if (SceneLibrary.options(d).isEmpty()) store.loadEffects(d) }) { Text("Browse") } }
            DreamView.capability(d)?.let {
                val group = store.homeGroups.firstOrNull { it.isDreamView && it.mainDevice.equals(d.id, ignoreCase = true) }
                SettingRowCompact("DreamView", group?.let { g -> "${g.name}" + (g.reportedLightCount?.let { " · $it lights" } ?: "") + ". Set members in Govee Home." } ?: "Starts the sync group set up in Govee Home") {
                    Switch(d.dreamView == true, { v -> store.setDreamView(d, v) }, Modifier.semantics { contentDescription = "DreamView" })
                }
            }
            store.readings[d.id]?.takeIf { it.isNotEmpty() }?.let { values ->
                Text("Readings", style = MaterialTheme.typography.labelLarge)
                values.forEach { r -> Row { Text(r.label, Modifier.weight(1f), color = MaterialTheme.colorScheme.onSurfaceVariant); Text(r.text) } }
            }
            Text("Details", style = MaterialTheme.typography.labelLarge)
            listOf("Model" to d.sku, "Connection" to (if (d.isDemo) "Demo" else listOfNotNull(d.ip?.let { "Local network ($it)" } ?: d.lastKnownIP?.let { "Last seen at $it" }, d.capabilities.isNotEmpty().takeIf { it }?.let { "Govee cloud" }).joinToString(" + ").ifEmpty { "Unknown" })).forEach { (k, v) ->
                Row { Text(k, Modifier.weight(1f), color = MaterialTheme.colorScheme.onSurfaceVariant); Text(v) }
            }
            if (d.ip != null) d.lanRTTMs?.let { ms ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Wi-Fi response", Modifier.weight(1f), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    // The badge: how fast this light answered its last probe.
                    Text(if (ms < 10) "%.1f ms".format(ms) else "%.0f ms".format(ms), style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold,
                        color = if (ms < 60) LumaColors.success.takeIf { MaterialTheme.colorScheme.surface.luminance() > 0.5f } ?: Color(0xFF5FD08A) else MaterialTheme.colorScheme.secondary,
                        modifier = Modifier.background(MaterialTheme.colorScheme.surfaceContainerHigh, CircleShape).padding(horizontal = 10.dp, vertical = 4.dp))
                }
            }
            if (!d.isDemo && d.lanAddress != null && color) SettingRowCompact("Per-LED streaming", "For RGBIC strips: live effects and sync color each LED over Wi-Fi (Govee's Razer mode). Leave off for bulbs and single-color lights.") {
                Switch(d.razerCapable == true, { store.setRazerCapable(d.id, it) }, Modifier.semantics { contentDescription = "Per-LED streaming" })
            }
            OutlinedButton({ saveLook = true }, Modifier.fillMaxWidth().height(48.dp)) { Text("Save this look as a scene") }
        }
        }
    }
    if (effects) EffectsDialog(store, d) { effects = false }
    if (saveLook) NameDialog("Save this look", "Scene name", "${d.displayName} look", onSave = { store.saveLook(it, listOf(d.id)) }) { saveLook = false }
}

@Composable
fun SettingRowCompact(title: String, detail: String, trailing: @Composable () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) { Text(title); Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        trailing()
    }
}

@Composable
private fun ColorPicker(d: LightDevice, onStream: (Int) -> Unit = {}, onPick: (Int) -> Unit) {
    val haptics = LocalHapticFeedback.current
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        ColorPresets.forEach { (name, rgb) ->
            val selected = d.rgb == rgb && (d.colorTemperature ?: 0) == 0
            val pop by animateFloatAsState(if (selected) 1f else 0f, spring(dampingRatio = 0.5f), label = "swatch")
            val c = rgbColor(rgb)
            Box(Modifier.size(48.dp).clickable(onClickLabel = name, indication = null, interactionSource = null) { haptics.performHapticFeedback(HapticFeedbackType.SegmentTick); onPick(rgb) }
                .semantics { contentDescription = name }
                .drawBehind {
                    val r = size.minDimension * (0.32f + 0.05f * pop)
                    if (pop > 0f) drawCircle(Brush.radialGradient(listOf(c.copy(alpha = 0.7f * pop), Color.Transparent), radius = size.minDimension * 0.75f), size.minDimension * 0.75f)
                    drawCircle(Brush.radialGradient(listOf(c.hueShifted(-14f), c), center.copy(x = center.x - r * 0.4f, y = center.y - r * 0.5f), r * 1.6f), r)
                    if (pop > 0f) drawCircle(Color.White, r * 0.28f, alpha = pop)
                })
        }
    }
    var hue by remember(d.id) { mutableFloatStateOf(0f) }
    Text("Custom hue", style = MaterialTheme.typography.labelLarge)
    GlowBar(hue, 0f..359f, List(13) { Color(android.graphics.Color.HSVToColor(floatArrayOf(it * 30f, 1f, 1f))) }, "Hue", { hue = it; onStream(android.graphics.Color.HSVToColor(floatArrayOf(it, 1f, 1f)) and 0xFFFFFF) },
        { onPick(android.graphics.Color.HSVToColor(floatArrayOf(hue, 1f, 1f)) and 0xFFFFFF) }, fill = false)
}

@Composable
fun WhitePicker(current: Int?, range: IntRange, onStream: (Int) -> Unit = {}, onPick: (Int) -> Unit) {
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        WhitePresets.forEach { (name, k) ->
            FilterChip(current == k, { onPick(k) }, { Text(name, maxLines = 1) }, Modifier.height(48.dp))
        }
    }
    var k by remember(current) { mutableFloatStateOf((current?.takeIf { it > 0 } ?: 4000).coerceIn(range).toFloat()) }
    Row { Text("Warm", Modifier.weight(1f), style = MaterialTheme.typography.labelMedium); Text("%,d K".format(k.toInt()), style = MaterialTheme.typography.labelMedium); Text("Cool", Modifier.weight(1f), style = MaterialTheme.typography.labelMedium, textAlign = androidx.compose.ui.text.style.TextAlign.End) }
    GlowBar(k, range.first.toFloat()..range.last.toFloat(), List(5) { kelvinColor(range.first + (range.last - range.first) * it / 4) }, "Color temperature",
        { k = it; onStream((it / 100).toInt() * 100) }, { onPick((k / 100).toInt() * 100) }, fill = false)
}

@Composable
private fun EffectsDialog(store: HomeStore, d: LightDevice, onDismiss: () -> Unit) {
    var query by remember { mutableStateOf("") }
    var kind by remember { mutableStateOf<SceneKind?>(null) }
    var sent by remember { mutableStateOf<String?>(null) }
    val all = SceneLibrary.options(d)
    AlertDialog(onDismissRequest = onDismiss, title = { Text("Effects · ${d.displayName}") }, confirmButton = { TextButton(onDismiss) { Text("Done") } },
        dismissButton = { if (!d.isDemo) TextButton({ store.loadEffects(d) }) { Text("Reload") } },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(query, { query = it }, singleLine = true, label = { Text("Search") }, modifier = Modifier.fillMaxWidth())
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    FilterChip(kind == null, { kind = null }, { Text("All") })
                    SceneKind.entries.filter { k -> all.any { it.kind == k } }.forEach { k -> FilterChip(kind == k, { kind = k }, { Text(k.title) }) }
                }
                val shown = SceneLibrary.filter(all, query, kind)
                if (shown.isEmpty()) Text(if (all.isEmpty()) "No effects loaded yet." else "No matches.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                LazyColumn(Modifier.height(320.dp)) {
                    items(shown, key = { it.id }) { o ->
                        Row(Modifier.fillMaxWidth().height(48.dp).clickable { store.perform(o.command, listOf(d.id)); sent = o.id }, verticalAlignment = Alignment.CenterVertically) {
                            Text(o.name, Modifier.weight(1f)); if (sent == o.id) Text("Sent ✓ ", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.secondary); Text(o.kind.title, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
        })
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun RoomAdjustSheet(store: HomeStore, room: String, onDismiss: () -> Unit) {
    val lights = store.devices.filter { it.room == room && it.isLight }
    val ids = lights.map { it.id }
    ModalBottomSheet(onDismiss) {
        Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 32.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Text("Adjust $room", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
            Text("${lights.size} lights", color = MaterialTheme.colorScheme.onSurfaceVariant)
            var b by remember { mutableFloatStateOf(lights.mapNotNull { it.brightness }.average().takeIf { !it.isNaN() }?.toFloat() ?: 50f) }
            GlowBar(b, 1f..100f, lights.filter { it.isLit }.map(::lightColor).ifEmpty { listOf(MaterialTheme.colorScheme.secondary) }, "Room brightness", { b = it; store.streamManualBrightness(it.toInt(), ids) },
                { store.perform(CapabilityCommand.brightness(b.toInt()), lights.filter { it.supports("brightness") }.map { it.id }) }) {
                Text("Brightness", Modifier.weight(1f), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                Text("${b.toInt()}%", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
            }
            if (lights.any { it.supports("colorTemperatureK") }) {
                Text("White", style = MaterialTheme.typography.labelLarge)
                WhitePicker(lights.mapNotNull { it.colorTemperature }.distinct().singleOrNull(), 2000..9000, onStream = { store.streamManualKelvin(it, ids) }) { store.setKelvin(it, ids) }
            }
            Text("Wind down or wake up", style = MaterialTheme.typography.labelLarge)
            TransitionActions(store, ids, onDismiss)
        }
    }
}

@Composable
fun NameDialog(title: String, label: String, initial: String, note: String? = null, onSave: (String) -> Boolean, onDismiss: () -> Unit) {
    var text by remember { mutableStateOf(initial) }
    AlertDialog(onDismissRequest = onDismiss, title = { Text(title) },
        text = { Column { OutlinedTextField(text, { text = it.take(64) }, singleLine = true, label = { Text(label) }); note?.let { Text(it, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 8.dp)) } } },
        confirmButton = { TextButton({ if (onSave(text)) onDismiss() }, enabled = text.isNotBlank()) { Text("Save") } },
        dismissButton = { TextButton(onDismiss) { Text("Cancel") } })
}

@Composable
private fun RenameDialog(d: LightDevice, onSave: (String?) -> Unit, onDismiss: () -> Unit) {
    var text by remember { mutableStateOf(d.displayName) }
    AlertDialog(onDismissRequest = onDismiss, title = { Text("Name") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(text, { text = it.take(64) }, singleLine = true, label = { Text("Light name") })
                Text("Only Luma uses this name. Govee Home keeps “${d.name}”.", style = MaterialTheme.typography.bodySmall)
                if (d.customName != null) AssistChip({ onSave(null); onDismiss() }, { Text("Use original name") })
            }
        },
        confirmButton = { TextButton({ onSave(text); onDismiss() }, enabled = text.isNotBlank()) { Text("Save") } },
        dismissButton = { TextButton(onDismiss) { Text("Cancel") } })
}

@Composable
private fun MoveDialog(d: LightDevice, rooms: List<String>, onMove: (String) -> Unit, onDismiss: () -> Unit) {
    var newRoom by remember { mutableStateOf("") }
    AlertDialog(onDismissRequest = onDismiss, title = { Text("Move ${d.displayName}") },
        text = {
            Column {
                rooms.filter { it != d.room }.forEach { r -> Text(r, Modifier.fillMaxWidth().height(48.dp).clickable { onMove(r); onDismiss() }.padding(vertical = 12.dp)) }
                Spacer(Modifier.width(8.dp))
                OutlinedTextField(newRoom, { newRoom = it.take(64) }, singleLine = true, label = { Text("New room") })
            }
        },
        confirmButton = { TextButton({ onMove(newRoom); onDismiss() }, enabled = newRoom.isNotBlank()) { Text("Move") } },
        dismissButton = { TextButton(onDismiss) { Text("Cancel") } })
}

/** Paints RGBIC segments locally, then sends one command per value in segment order (SegmentPainterCard.swift). */
@Composable
private fun SegmentPainter(store: HomeStore, d: LightDevice, schemas: List<SegmentPaint>) {
    var which by remember(d.id) { mutableStateOf(0) }
    val schema = schemas[which.coerceIn(schemas.indices)]
    var paint by remember(d.id, schema.instance) { mutableStateOf(mapOf<Int, Int>()) }
    var selected by remember(d.id, schema.instance) { mutableStateOf(setOf<Int>()) }
    var level by remember { mutableFloatStateOf(60f) }
    Text("Segment painter · ${paint.size} of ${schema.indexes.size} painted", style = MaterialTheme.typography.labelLarge)
    if (schemas.size > 1) SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        schemas.forEachIndexed { i, sc -> SegmentedButton(which == i, { which = i }, SegmentedButtonDefaults.itemShape(i, schemas.size)) { Text(if (sc.isColor) "Color" else "Brightness") } }
    }
    // The strip as it will look: painted segments over what it shows now.
    if (schema.isColor) LookStrip(schema.indexes.mapIndexed { slot, i -> paint[i]?.let(::rgbColor) ?: d.palette?.takeIf { it.size == schema.indexes.size }?.let { rgbColor(it[slot]) } ?: lightColor(d) }, 1f, Modifier.fillMaxWidth().padding(vertical = 6.dp), height = 14.dp)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        schema.indexes.forEach { i ->
            val v = paint[i]
            val on = i in selected
            val bg = when { v == null -> MaterialTheme.colorScheme.surfaceContainerHigh; schema.isColor -> rgbColor(v); else -> MaterialTheme.colorScheme.primary.copy(alpha = 0.2f + 0.8f * v / maxOf(1, schema.valueRange.last)) }
            Box(Modifier.size(40.dp).background(bg, RoundedCornerShape(6.dp))
                .border(if (on) 2.dp else 1.dp, if (on) MaterialTheme.colorScheme.secondary else MaterialTheme.colorScheme.outlineVariant, RoundedCornerShape(6.dp))
                .clickable { selected = if (on) selected - i else selected + i }
                .semantics { contentDescription = "Segment ${i + 1}" + (if (on) ", selected" else "") }, contentAlignment = Alignment.Center) {
                Text("${i + 1}", style = MaterialTheme.typography.labelSmall, color = if (v != null && schema.isColor && rgbColor(v).luminance() < 0.45f) Color.White else MaterialTheme.colorScheme.onSurface)
            }
        }
    }
    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        TextButton({ selected = schema.indexes.toSet() }) { Text("All") }
        TextButton({ selected = schema.indexes.filterIndexed { n, _ -> n % 2 == 0 }.toSet() }) { Text("Every other") }
        TextButton({ selected = emptySet() }, enabled = selected.isNotEmpty()) { Text("None") }
    }
    if (schema.isColor) {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            ColorPresets.forEach { (name, rgb) ->
                Box(Modifier.size(40.dp).background(rgbColor(rgb), CircleShape).clickable(enabled = selected.isNotEmpty(), onClickLabel = "Paint $name") { paint = paint + selected.associateWith { rgb } }
                    .semantics { contentDescription = "Paint $name" })
            }
            OutlinedButton({
                val picked = schema.indexes.filter { it in selected }
                paint = paint + picked.mapIndexed { n, i -> i to (android.graphics.Color.HSVToColor(floatArrayOf(360f * n / picked.size, 1f, 1f)) and 0xFFFFFF) }
            }, enabled = selected.size > 1) { Text("Rainbow") }
        }
    } else Row(verticalAlignment = Alignment.CenterVertically) {
        Slider(level, { level = it }, Modifier.weight(1f), valueRange = schema.valueRange.first.toFloat()..schema.valueRange.last.toFloat())
        TextButton({ paint = paint + selected.associateWith { level.toInt() } }, enabled = selected.isNotEmpty()) { Text("Paint ${level.toInt()}%") }
    }
    if (schema.isColor) {
        // Whole-strip looks: one tap fills every segment.
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            GradientPreset.entries.forEach { preset ->
                AssistChip({ paint = schema.indexes.zip(SpatialGradient.strip(preset.colors, schema.indexes.size)).toMap() }, { Text(preset.title) },
                    leadingIcon = { Box(Modifier.size(18.dp).background(Brush.horizontalGradient(preset.colors.map(::rgbColor)), CircleShape)) })
            }
        }
        var from by remember { mutableStateOf(ColorPresets[5].second) }
        var to by remember { mutableStateOf(ColorPresets[7].second) }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            GradientEnd("From", from) { from = it }
            GradientEnd("To", to) { to = it }
            OutlinedButton({
                // Across the selected segments in strip order, or the whole strip when none are selected.
                val across = schema.indexes.filter { it in selected }.ifEmpty { schema.indexes }
                paint = paint + across.zip(SpatialGradient.strip(listOf(from, to), across.size))
            }) { Text("Gradient") }
        }
    }
    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        // Unpainted segments travel as gaps, so a half-painted strip mirrors and shifts as drawn.
        fun rearranged(change: (List<Int?>) -> List<Int?>) = schema.indexes.zip(change(schema.indexes.map { paint[it] })).mapNotNull { (i, v) -> v?.let { i to it } }.toMap()
        TextButton({ paint = rearranged { SpatialGradient.mirror(it) } }, enabled = paint.isNotEmpty()) { Text("Mirror") }
        TextButton({ paint = rearranged { SpatialGradient.shift(it, -1) } }, enabled = paint.isNotEmpty()) { Text("◀ Shift") }
        TextButton({ paint = rearranged { SpatialGradient.shift(it, 1) } }, enabled = paint.isNotEmpty()) { Text("Shift ▶") }
    }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        androidx.compose.material3.Button({ runCatching { schema.commands(paint) }.onSuccess { store.perform(it, d) }.onFailure { store.message = it.message } }, enabled = paint.isNotEmpty()) { Text("Apply") }
        OutlinedButton({
            runCatching { schema.commands(paint) }.onSuccess { cmds -> store.saveScene(LightScene(name = "${d.displayName} segments", symbol = "paintpalette", steps = cmds.map { SceneStep(deviceID = d.id, command = it) })) }
        }, enabled = paint.isNotEmpty()) { Text("Save as scene") }
        TextButton({ paint = emptyMap(); selected = emptySet() }, enabled = paint.isNotEmpty()) { Text("Clear") }
    }
    Text("Segments sharing a value are sent as one command, in segment order.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

/** One end of the two-color gradient: a swatch that opens the color list. */
@Composable
private fun GradientEnd(label: String, rgb: Int, onPick: (Int) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Box {
        Row(Modifier.height(48.dp).clip(CircleShape).clickable(onClickLabel = "Choose the $label color") { menu = true }.padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(28.dp).background(rgbColor(rgb), CircleShape))
            Text(label, Modifier.padding(start = 6.dp), style = MaterialTheme.typography.labelLarge)
        }
        DropdownMenu(menu, { menu = false }) {
            ColorPresets.forEach { (name, c) -> DropdownMenuItem({ Text(name) }, { menu = false; onPick(c) }, leadingIcon = { Box(Modifier.size(18.dp).background(rgbColor(c), CircleShape)) }) }
        }
    }
}
