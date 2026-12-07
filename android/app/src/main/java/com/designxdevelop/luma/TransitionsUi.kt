package com.designxdevelop.luma

import android.os.SystemClock
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.designxdevelop.luma.core.TransitionEngine
import com.designxdevelop.luma.core.TransitionKind
import com.designxdevelop.luma.core.TransitionPlan
import com.designxdevelop.luma.core.newId
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Sleep Fade and Sunrise Wake-Up: each run ramps its lights from elapsed time, so a late tick lands on
 * the right value. A manual change to a light takes it out of the run.
 * ponytail: runs while Luma is open (the screen may be off, the app may not be killed). A foreground
 * service would make a 60-minute fade survive anything; add one if people report fades stopping.
 */
class TransitionController(private val store: HomeStore) {
    /** [startedAt] is on the uptime clock, which keeps counting while the phone sleeps. */
    data class Run(val id: String = newId(), val kind: TransitionKind, val durationSeconds: Double, val plans: Map<String, TransitionPlan>, val startedAt: Long) {
        fun elapsed() = (SystemClock.elapsedRealtime() - startedAt) / 1000.0
    }

    var runs by mutableStateOf<List<Run>>(emptyList()); private set
    private val jobs = HashMap<String, Job>()

    fun active(deviceID: String) = runs.any { deviceID in it.plans }

    fun start(kind: TransitionKind, minutes: Int, ids: Collection<String>) {
        val lights = store.devices.filter { it.id in ids && it.isLight && it.online != false && it.supports("brightness") }
            // Fading a light that's already off does nothing.
            .filter { kind == TransitionKind.SunriseWake || it.power == true }
        if (lights.isEmpty()) { store.message = if (kind == TransitionKind.SleepFade) "Sleep Fade dims lights that are on. Turn some on first." else "No dimmable lights to wake."; return }
        val chosen = lights.map { it.id }
        store.effects.yieldTo(chosen); yieldTo(chosen)
        val seconds = minutes.coerceIn(1, 180) * 60.0
        val run = Run(kind = kind, durationSeconds = seconds, startedAt = SystemClock.elapsedRealtime(), plans = lights.associate { d ->
            val sleep = kind == TransitionKind.SleepFade
            d.id to TransitionPlan(kind, seconds, brightness = if (sleep) d.brightness?.takeIf { it > 0 } ?: 80 else 100,
                kelvin = (if (sleep) d.colorTemperature?.takeIf { it > 0 } ?: 4000 else 5600).coerceIn(store.kelvinRange(d)), color = d.supports("colorRgb"))
        })
        runs = runs + run
        store.log("${kind.title} started: $minutes min on ${chosen.size} ${if (chosen.size == 1) "light" else "lights"}.")
        jobs[run.id] = store.engineScope.launch {
            var previous: Double? = null
            while (true) {
                val current = runs.firstOrNull { it.id == run.id } ?: return@launch
                val elapsed = current.elapsed()
                for ((id, plan) in current.plans) {
                    val light = store.devices.firstOrNull { it.id == id } ?: continue
                    TransitionEngine.commands(plan, elapsed, previous).filter { light.supports(it.instance) }.forEach { store.perform(it, listOf(id), manual = false) }
                }
                previous = elapsed
                if (elapsed >= seconds) break
                delay((minOf(TransitionEngine.tickSeconds(run.plans.values.first()), seconds - elapsed) * 1000).toLong().coerceAtLeast(250))
            }
            runs = runs.filter { it.id != run.id }; jobs.remove(run.id)
            store.log("${kind.title} finished.")
        }
    }

    /** Stops one run, or all of them. Lights stay where the ramp left them. */
    fun cancel(id: String? = null) {
        val gone = runs.filter { id == null || it.id == id }
        gone.forEach { jobs.remove(it.id)?.cancel() }
        runs = runs - gone.toSet()
    }

    fun yieldTo(touched: Collection<String>) {
        if (runs.none { r -> touched.any { it in r.plans } }) return
        runs = runs.map { it.copy(plans = it.plans - touched.toSet()) }
        runs.filter { it.plans.isEmpty() }.forEach { cancel(it.id) }
    }
}

/** Every running fade or sunrise: what, how many lights, time left, Cancel. */
@Composable
fun TransitionBanners(store: HomeStore) {
    store.transitions.runs.forEach { run ->
        val elapsed by produceState(run.elapsed(), run.id) { while (true) { value = run.elapsed(); delay(1_000) } }
        val plan = run.plans.values.firstOrNull() ?: return@forEach
        val left = TransitionEngine.countdown(TransitionEngine.remainingSeconds(plan, elapsed))
        val sample = TransitionEngine.sample(plan, elapsed)
        val color = sample.rgb?.let(::rgbColor) ?: kelvinColor(sample.kelvin ?: 2700)
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp).background(MaterialTheme.colorScheme.surfaceContainer, RoundedCornerShape(20.dp)).padding(start = 16.dp, end = 6.dp, top = 10.dp, bottom = 14.dp)
            .semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(run.kind.title, fontWeight = FontWeight.SemiBold)
                    Text("${run.plans.size} ${if (run.plans.size == 1) "light" else "lights"} · ${sample.brightness}%", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                Text(left, Modifier.semantics { contentDescription = "$left left" }, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                TextButton({ store.transitions.cancel(run.id) }) { Text("Cancel") }
            }
            LookStrip(listOf(color.hueShifted(-12f), color), (1 - TransitionEngine.progress(plan, elapsed)).toFloat(), Modifier.fillMaxWidth().padding(top = 8.dp, end = 10.dp))
        }
    }
}

/** One tap, then a length: Sleep Fade or Sunrise Wake-Up for these lights. */
@Composable
fun TransitionActions(store: HomeStore, ids: Collection<String>, onStarted: () -> Unit = {}) {
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        TransitionKind.entries.forEach { kind ->
            var menu by remember { mutableStateOf(false) }
            Box(Modifier.weight(1f)) {
                OutlinedButton({ menu = true }, Modifier.fillMaxWidth().height(48.dp)) { Text(kind.title, maxLines = 1) }
                DropdownMenu(menu, { menu = false }) {
                    kind.minutes.forEach { m -> DropdownMenuItem({ Text("$m minutes") }, { menu = false; store.transitions.start(kind, m, ids); onStarted() }) }
                }
            }
        }
    }
}
