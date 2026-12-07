package com.designxdevelop.luma.wear

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.wear.compose.foundation.lazy.TransformingLazyColumn
import androidx.wear.compose.foundation.lazy.rememberTransformingLazyColumnState
import androidx.wear.compose.material3.AppScaffold
import androidx.wear.compose.material3.Button
import androidx.wear.compose.material3.FilledTonalButton
import androidx.wear.compose.material3.ListHeader
import androidx.wear.compose.material3.MaterialTheme
import androidx.wear.compose.material3.ScreenScaffold
import androidx.wear.compose.material3.SwitchButton
import androidx.wear.compose.material3.Text
import com.google.android.gms.wearable.DataClient
import com.google.android.gms.wearable.DataEvent
import com.google.android.gms.wearable.DataEventBuffer
import com.google.android.gms.wearable.DataMapItem
import com.google.android.gms.wearable.Wearable
import kotlinx.coroutines.delay
import org.json.JSONArray
import org.json.JSONObject

/**
 * Rooms and scenes from the phone (WearSync on the phone). Taps are sent back as messages; the phone does the control.
 * The watch shows each change at once and the phone's next state corrects it if the change didn't happen.
 */
class WatchActivity : ComponentActivity(), DataClient.OnDataChangedListener {
    data class Light(val id: String, val name: String, val room: String, val on: Boolean, val brightness: Int, val dims: Boolean)
    data class Scene(val id: String, val name: String)
    private var lights by mutableStateOf<List<Light>?>(null)
    private var scenes by mutableStateOf<List<Scene>>(emptyList())
    private var demo by mutableStateOf(false)
    /** The scene just sent, for a moment of "Sent". */
    private var sentScene by mutableStateOf<String?>(null)
    /** Why nothing happened, when the phone can't be reached. */
    private var problem by mutableStateOf<String?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            MaterialTheme {
                AppScaffold {
                    val state = rememberTransformingLazyColumnState()
                    val haptics = LocalHapticFeedback.current
                    LaunchedEffect(sentScene) { if (sentScene != null) { delay(2_000); sentScene = null } }
                    fun power(ids: List<String>, on: Boolean) {
                        haptics.performHapticFeedback(if (on) HapticFeedbackType.ToggleOn else HapticFeedbackType.ToggleOff)
                        lights = lights?.map { if (it.id in ids) it.copy(on = on) else it }
                        send("/luma/power", JSONObject().put("ids", JSONArray(ids)).put("on", on))
                    }
                    ScreenScaffold(scrollState = state) { padding ->
                        TransformingLazyColumn(state = state, contentPadding = padding) {
                            item { ListHeader { Text(if (demo) "Luma demo" else "Luma") } }
                            problem?.let { p -> item { Text(p, textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.error, modifier = Modifier.fillMaxWidth()) } }
                            val all = lights
                            if (all == null) item { Text("Open Luma on your phone.", textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth()) }
                            else {
                                item {
                                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                        Button({ power(all.map { it.id }, true) }, Modifier.weight(1f), enabled = all.any { !it.on }) { Text("All on", Modifier.fillMaxWidth(), textAlign = TextAlign.Center) }
                                        FilledTonalButton({ power(all.map { it.id }, false) }, Modifier.weight(1f), enabled = all.any { it.on }) { Text("All off", Modifier.fillMaxWidth(), textAlign = TextAlign.Center) }
                                    }
                                }
                                // Brightness for the lights that are on, in steps of ten.
                                val dimmable = all.filter { it.on && it.dims }
                                if (dimmable.isNotEmpty()) item {
                                    val level = dimmable.map { it.brightness }.average().toInt()
                                    fun dim(to: Int) {
                                        val value = to.coerceIn(1, 100)
                                        haptics.performHapticFeedback(HapticFeedbackType.SegmentTick)
                                        lights = all.map { if (it in dimmable) it.copy(brightness = value) else it }
                                        send("/luma/brightness", JSONObject().put("ids", JSONArray(dimmable.map { it.id })).put("value", value))
                                    }
                                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                                        FilledTonalButton({ dim((level - 1) / 10 * 10) }, Modifier.weight(1f).semantics { contentDescription = "Dimmer" }, enabled = level > 1) { Text("−", Modifier.fillMaxWidth(), textAlign = TextAlign.Center) }
                                        Text("$level%", Modifier.weight(1f).semantics { contentDescription = "Brightness $level percent" }, textAlign = TextAlign.Center, style = MaterialTheme.typography.titleMedium)
                                        FilledTonalButton({ dim(level / 10 * 10 + 10) }, Modifier.weight(1f).semantics { contentDescription = "Brighter" }, enabled = level < 100) { Text("+", Modifier.fillMaxWidth(), textAlign = TextAlign.Center) }
                                    }
                                }
                                all.groupBy { it.room }.toSortedMap().forEach { (room, roomLights) ->
                                    item {
                                        val lit = roomLights.count { it.on }
                                        SwitchButton(lit > 0, { v -> power(roomLights.map { it.id }, v) }, Modifier.fillMaxWidth(),
                                            secondaryLabel = { Text(if (lit > 0) "$lit of ${roomLights.size} on" else "Off") }) { Text(room) }
                                    }
                                }
                                if (scenes.isNotEmpty()) item { ListHeader { Text("Scenes") } }
                                scenes.forEach { s ->
                                    item {
                                        Button({ haptics.performHapticFeedback(HapticFeedbackType.Confirm); sentScene = s.id; send("/luma/scene", JSONObject().put("id", s.id)) }, Modifier.fillMaxWidth()) {
                                            Text(if (sentScene == s.id) "Sent: ${s.name}" else s.name)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        val client = Wearable.getDataClient(this)
        client.addListener(this)
        client.dataItems.addOnSuccessListener { items -> items.forEach { if (it.uri.path == "/luma/state") read(DataMapItem.fromDataItem(it).dataMap.getString("state")) }; items.release() }
    }

    override fun onPause() { Wearable.getDataClient(this).removeListener(this); super.onPause() }

    override fun onDataChanged(events: DataEventBuffer) {
        events.forEach { if (it.type == DataEvent.TYPE_CHANGED && it.dataItem.uri.path == "/luma/state") read(DataMapItem.fromDataItem(it.dataItem).dataMap.getString("state")) }
    }

    private fun read(json: String?) {
        val o = runCatching { JSONObject(json ?: return) }.getOrNull() ?: return
        demo = o.optBoolean("demo")
        // brightness and dims are absent from an older phone app: the brightness row then stays hidden.
        lights = o.optJSONArray("lights")?.let { a -> (0 until a.length()).map { a.getJSONObject(it).run { Light(getString("id"), getString("name"), getString("room"), getBoolean("on"), optInt("brightness"), optBoolean("dims")) } } }
        scenes = o.optJSONArray("scenes")?.let { a -> (0 until a.length()).map { a.getJSONObject(it).run { Scene(getString("id"), getString("name")) } } }.orEmpty()
    }

    private fun send(path: String, body: JSONObject) {
        Wearable.getNodeClient(this).connectedNodes.addOnSuccessListener { nodes ->
            problem = if (nodes.isEmpty()) "Phone not connected." else null
            nodes.forEach { node -> Wearable.getMessageClient(this).sendMessage(node.id, path, body.toString().toByteArray()).addOnFailureListener { problem = "Couldn't reach your phone." } }
        }.addOnFailureListener { problem = "Couldn't reach your phone." }
    }
}
