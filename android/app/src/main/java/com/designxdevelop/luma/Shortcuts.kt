package com.designxdevelop.luma

import android.content.Context
import android.graphics.drawable.Icon
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.action.ActionParameters
import androidx.glance.action.actionParametersOf
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetManager
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.action.ActionCallback
import androidx.glance.appwidget.action.actionRunCallback
import androidx.glance.appwidget.cornerRadius
import androidx.glance.appwidget.provideContent
import androidx.glance.appwidget.updateAll
import androidx.glance.background
import androidx.glance.layout.Alignment
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import androidx.glance.color.ColorProvider as DayNight
import androidx.glance.layout.width
import androidx.glance.unit.ColorProvider
import com.designxdevelop.luma.core.CapabilityCommand
import com.designxdevelop.luma.core.GoveeCloud
import com.designxdevelop.luma.core.LightDevice
import com.designxdevelop.luma.core.SavedHome
import com.designxdevelop.luma.core.SceneStep
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Power for the tile, widget and watch. A live app does it through its store (so state and log stay
 * current); otherwise commands go out headlessly like a scheduled scene and home.json is updated.
 * The demo home only exists inside the running app, so these do nothing for it when it's closed.
 */
object LightControl {
    /** Process-wide, so a closing shade or a finished watch message can't cancel a request in flight. */
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    fun home(context: Context): SavedHome = HomeStore.live?.home ?: HomeFile.load(context) ?: SavedHome()
    fun demo(context: Context) = HomeStore.live?.demo ?: HomeFile.demo(context)

    suspend fun setPower(context: Context, ids: Collection<String>, on: Boolean) =
        send(context, ids, CapabilityCommand.power(on), "turn ${if (on) "on" else "off"}") { it.copy(power = on) }

    suspend fun setBrightness(context: Context, ids: Collection<String>, percent: Int) {
        val value = percent.coerceIn(1, 100)
        send(context, ids, CapabilityCommand.brightness(value), "dim") { it.copy(brightness = value) }
    }

    /** One command to many lights, all at once: the tile, widget and watch turn a whole home on in one round trip, not one per light. */
    private suspend fun send(context: Context, ids: Collection<String>, command: CapabilityCommand, verb: String, applied: (LightDevice) -> LightDevice) {
        HomeStore.live?.let { s -> withContext(Dispatchers.Main) { s.perform(command, ids.filter { id -> s.devices.any { it.id == id && it.isLight && it.supports(command.instance) } }) }; return }
        if (HomeFile.demo(context)) return
        val home = HomeFile.load(context) ?: return
        val targets = home.devices.filter { it.id in ids && it.isLight && it.supports(command.instance) }
        val cloud = KeyStore.read(context)?.let(::GoveeCloud)
        // One run per light, in parallel, so only lights that were sent are saved as changed.
        val sent = coroutineScope {
            targets.map { light -> async { light.takeIf { HeadlessScene.run(listOf(SceneStep(deviceID = it.id, command = command)), home.devices, cloud) == 0 } } }.awaitAll().filterNotNull()
        }
        if (sent.size < targets.size) HomeFile.note(context, "Couldn't $verb ${targets.size - sent.size} of ${targets.size} lights. Lights need to be on this Wi-Fi, or reachable through Govee cloud with your API key.")
        if (sent.isNotEmpty()) runCatching { HomeFile.save(context, home.copy(devices = home.devices.map { if (it in sent) applied(it) else it })) }
            .onFailure { HomeFile.note(context, "Couldn't save light state: ${it.message}") }
    }

    suspend fun runScene(context: Context, sceneID: String) {
        HomeStore.live?.let { s -> withContext(Dispatchers.Main) { s.home.scenes.firstOrNull { it.id == sceneID }?.let(s::runScene) }; return }
        if (HomeFile.demo(context)) return
        val home = HomeFile.load(context) ?: return
        val scene = home.scenes.firstOrNull { it.id == sceneID } ?: return
        val failed = HeadlessScene.run(scene.steps, home.devices, KeyStore.read(context)?.let(::GoveeCloud))
        if (failed > 0) HomeFile.note(context, "${scene.name}: $failed of ${scene.steps.size} steps weren't sent.")
    }

    /** Refreshes the tile and widgets after any power change. */
    fun changed(context: Context) {
        TileService.requestListeningState(context, android.content.ComponentName(context, AllLightsTile::class.java))
        scope.launch { runCatching { RoomsWidget().updateAll(context) } }
        WearSync.publish(context)
    }

    fun lights(home: SavedHome): List<LightDevice> = home.devices.filter { it.isLight }
}

/** Quick Settings: one tap turns every light off, or back on when all are off. */
class AllLightsTile : TileService() {
    override fun onStartListening() {
        val lights = LightControl.lights(LightControl.home(this))
        qsTile?.apply {
            state = when { lights.isEmpty() -> Tile.STATE_UNAVAILABLE; lights.any { it.power == true } -> Tile.STATE_ACTIVE; else -> Tile.STATE_INACTIVE }
            label = "Lights"
            subtitle = if (lights.isEmpty()) "None yet" else "${lights.count { it.power == true }} of ${lights.size} on"
            icon = Icon.createWithResource(this@AllLightsTile, R.drawable.ic_tile_light)
            updateTile()
        }
    }

    override fun onClick() {
        val lights = LightControl.lights(LightControl.home(this))
        if (lights.isEmpty()) return
        val on = lights.none { it.power == true }
        val app = applicationContext
        LightControl.scope.launch {
            LightControl.setPower(app, lights.map { it.id }, on)
            withContext(Dispatchers.Main) { runCatching { onStartListening() } } // The tile may be gone by now.
            LightControl.changed(app)
        }
    }
}

/** Home screen widget (Glance): all on / all off, a switch per room with how many are on, and the first scenes. */
class RoomsWidget : GlanceAppWidget() {
    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val home = LightControl.home(context)
        val rooms = LightControl.lights(home).groupBy { it.room }.toList().sortedBy { it.first.lowercase() }.take(4)
        val scenes = home.scenes.take(3).map { it.id to it.name }
        val any = LightControl.lights(home).isNotEmpty()
        provideContent { WidgetContent(rooms, scenes, any) }
    }

    // Day and night pairs from LumaTheme, so the widget follows the system theme like the app does.
    private val background = DayNight(Color(0xFFF5F5F7), Color(0xFF161618))
    private val card = DayNight(Color.White, Color(0xFF2A2A2E))
    private val text = DayNight(Color(0xFF1B1B1F), Color(0xFFECECEF))
    private val muted = DayNight(Color(0xFF6B6B70), Color(0xFFA0A0A8))
    private val accent = DayNight(Color(0xFFB95500), Color(0xFFFFA347))
    private val accentFill = DayNight(Color(0xFFF8E1CC), Color(0xFF4A2A10))

    @Composable
    private fun Pill(label: String, strong: Boolean, modifier: GlanceModifier, action: androidx.glance.action.Action) {
        Text(label, modifier.background(if (strong) accentFill else card).cornerRadius(14.dp).padding(horizontal = 10.dp, vertical = 7.dp).clickable(action),
            style = TextStyle(fontSize = 13.sp, fontWeight = FontWeight.Medium, color = if (strong) accent else text, textAlign = androidx.glance.text.TextAlign.Center), maxLines = 1)
    }

    @Composable
    private fun WidgetContent(rooms: List<Pair<String, List<LightDevice>>>, scenes: List<Pair<String, String>>, any: Boolean) {
        Column(GlanceModifier.fillMaxSize().background(background).cornerRadius(20.dp).padding(12.dp)) {
            Row(GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("Luma", GlanceModifier.defaultWeight(), style = TextStyle(fontWeight = FontWeight.Bold, fontSize = 16.sp, color = text))
                if (any) {
                    Pill("All on", true, GlanceModifier, actionRunCallback<ToggleRoom>(actionParametersOf(ToggleRoom.on to true)))
                    Spacer(GlanceModifier.width(6.dp))
                    Pill("All off", false, GlanceModifier, actionRunCallback<ToggleRoom>(actionParametersOf(ToggleRoom.on to false)))
                }
            }
            Spacer(GlanceModifier.height(6.dp))
            if (rooms.isEmpty()) Text("Open Luma to find your lights.", style = TextStyle(fontSize = 13.sp, color = muted))
            rooms.forEach { (room, lights) ->
                val lit = lights.count { it.power == true }
                Row(GlanceModifier.fillMaxWidth().padding(vertical = 5.dp).clickable(actionRunCallback<ToggleRoom>(actionParametersOf(ToggleRoom.room to room, ToggleRoom.on to (lit == 0)))),
                    verticalAlignment = Alignment.CenterVertically) {
                    Text(room, GlanceModifier.defaultWeight(), style = TextStyle(fontSize = 14.sp, color = text), maxLines = 1)
                    Text(if (lit > 0) "$lit of ${lights.size} on" else "Off", style = TextStyle(fontSize = 13.sp, fontWeight = FontWeight.Medium, color = if (lit > 0) accent else muted))
                }
            }
            if (scenes.isNotEmpty()) {
                Spacer(GlanceModifier.defaultWeight())
                Row(GlanceModifier.fillMaxWidth()) {
                    scenes.forEachIndexed { i, (id, name) ->
                        if (i > 0) Spacer(GlanceModifier.width(6.dp))
                        Pill(name, false, GlanceModifier.defaultWeight(), actionRunCallback<RunWidgetScene>(actionParametersOf(RunWidgetScene.scene to id)))
                    }
                }
            }
        }
    }
}

/** A room's lights, or every light when no room is given. */
class ToggleRoom : ActionCallback {
    override suspend fun onAction(context: Context, glanceId: GlanceId, parameters: ActionParameters) {
        val room = parameters[room]
        val home = LightControl.home(context)
        LightControl.setPower(context, LightControl.lights(home).filter { room == null || it.room == room }.map { it.id }, parameters[on] ?: false)
        RoomsWidget().update(context, glanceId)
        LightControl.changed(context)
    }

    companion object {
        val room = ActionParameters.Key<String>("room")
        val on = ActionParameters.Key<Boolean>("on")
    }
}

class RunWidgetScene : ActionCallback {
    override suspend fun onAction(context: Context, glanceId: GlanceId, parameters: ActionParameters) {
        LightControl.runScene(context, parameters[scene] ?: return)
        RoomsWidget().update(context, glanceId)
        LightControl.changed(context)
    }

    companion object { val scene = ActionParameters.Key<String>("scene") }
}

class RoomsWidgetReceiver : GlanceAppWidgetReceiver() { override val glanceAppWidget: GlanceAppWidget = RoomsWidget() }

