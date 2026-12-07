package com.designxdevelop.luma.core

import java.text.Normalizer

// The Quick Command bar: typed shorthand like "office 40%", "bed off", "living warm", "2700k",
// "aurora", "sleep 15" or "all on", resolved against this home's rooms, lights and scenes.

sealed interface QuickAction {
    data class Power(val ids: List<String>, val on: Boolean) : QuickAction
    data class Brightness(val ids: List<String>, val percent: Int) : QuickAction
    data class Kelvin(val ids: List<String>, val kelvin: Int) : QuickAction
    data class Color(val ids: List<String>, val rgb: Int) : QuickAction
    data class Effect(val ids: List<String>, val preset: LiveEffectPreset) : QuickAction
    data class Transition(val ids: List<String>, val kind: TransitionKind, val minutes: Int) : QuickAction
    data class Scene(val sceneID: String) : QuickAction
}

/** One row in the sheet: what it will do, in words, and the actions behind it (run in order). */
data class QuickSuggestion(val title: String, val detail: String, val actions: List<QuickAction>) {
    val id: String get() = "$title|$detail"
}

object QuickCommand {
    private val colors = mapOf("red" to 0xFF3B30, "orange" to 0xFF9500, "yellow" to 0xFFD60A, "green" to 0x34C759, "teal" to 0x00C7BE, "cyan" to 0x00C7BE,
        "blue" to 0x0A84FF, "purple" to 0xAF52DE, "violet" to 0xAF52DE, "pink" to 0xFF2D95, "magenta" to 0xFF2D95)
    private val whites = mapOf("warm" to 2700, "cozy" to 2700, "soft" to 3000, "neutral" to 4000, "cool" to 5000, "daylight" to 6500, "white" to 4000)
    private val everything = setOf("all", "everything", "everywhere", "home", "lights")
    private val filler = setOf("to", "the", "at", "set", "turn", "switch", "make", "light", "room", "min", "mins", "minute", "minutes", "for", "in")

    private fun fold(s: String) = Normalizer.normalize(s, Normalizer.Form.NFD).replace(Regex("\\p{M}+"), "").lowercase()
    private fun words(s: String) = fold(s).split(Regex("[^a-z0-9%]+")).filter { it.isNotEmpty() }

    /**
     * Suggestions for what was typed, best first. The first is the typed command itself when it
     * parses; scenes and effects whose names match follow. An empty query lists the everyday ones.
     */
    fun suggest(query: String, devices: List<LightDevice>, scenes: List<LightScene>): List<QuickSuggestion> {
        val lights = devices.filter { it.isLight }
        val all = lights.map { it.id }
        val terms = words(query)
        if (terms.isEmpty()) return buildList {
            if (lights.isNotEmpty()) {
                add(QuickSuggestion("All on", "Turn on every light", listOf(QuickAction.Power(all, true))))
                add(QuickSuggestion("All off", "Turn off every light", listOf(QuickAction.Power(all, false))))
            }
            scenes.take(6).forEach { add(QuickSuggestion(it.name, "Scene", listOf(QuickAction.Scene(it.id)))) }
            if (lights.isNotEmpty()) LiveEffectPreset.entries.filter { it != LiveEffectPreset.CustomPalette }.forEach {
                add(QuickSuggestion(it.title, "Live effect on every light", listOf(QuickAction.Effect(all, it))))
            }
        }
        val out = mutableListOf<QuickSuggestion>()
        parse(terms, lights)?.let(out::add)
        val folded = terms.joinToString(" ")
        scenes.filter { fold(it.name).contains(folded) }.take(5).forEach { out += QuickSuggestion(it.name, "Scene", listOf(QuickAction.Scene(it.id))) }
        if (lights.isNotEmpty()) LiveEffectPreset.entries.filter { p -> fold(p.title).contains(folded) && out.none { it.actions == listOf(QuickAction.Effect(all, p)) } }
            .forEach { out += QuickSuggestion(it.title, "Live effect on every light", listOf(QuickAction.Effect(all, it))) }
        return out.distinctBy { it.id }
    }

    /** The typed command, or null when a word isn't understood (so "liv" alone suggests nothing destructive). */
    private fun parse(terms: List<String>, lights: List<LightDevice>): QuickSuggestion? {
        if (lights.isEmpty()) return null
        var rest = terms.filter { it !in filler }
        // Scope: leading words that name a room or a light. Rooms win over lights with the same word.
        var scope: List<LightDevice> = lights
        var scopeName = "Every light"
        if (rest.firstOrNull() in everything) rest = rest.drop(1)
        else {
            var taken = 0
            for (n in minOf(3, rest.size) downTo 1) {
                val phrase = rest.take(n)
                if (phrase.any { it == "on" || it == "off" }) continue // "off" is a command, not the start of "Office".
                val rooms = lights.map { it.room }.distinct().filter { matches(it, phrase) }
                val named = lights.filter { matches(it.displayName, phrase) }
                if (rooms.isNotEmpty()) { scope = lights.filter { it.room in rooms }; scopeName = rooms.joinToString(", "); taken = n; break }
                if (named.isNotEmpty()) { scope = named; scopeName = named.joinToString(", ") { it.displayName }; taken = n; break }
            }
            rest = rest.drop(taken)
        }
        if (rest.isEmpty()) return null
        val ids = scope.map { it.id }
        val actions = mutableListOf<QuickAction>()
        val said = mutableListOf<String>()
        var i = 0
        while (i < rest.size) {
            val w = rest[i]
            val next = rest.getOrNull(i + 1)
            val number = w.removeSuffix("%").toIntOrNull()
            when {
                w == "on" || w == "off" -> { actions += QuickAction.Power(ids, w == "on"); said += w }
                w == "sleep" || w == "sunrise" || w == "wake" -> {
                    val kind = if (w == "sleep") TransitionKind.SleepFade else TransitionKind.SunriseWake
                    val minutes = next?.toIntOrNull()?.takeIf { it in 1..180 }
                    if (minutes != null) i++
                    actions += QuickAction.Transition(ids, kind, minutes ?: kind.minutes[1]); said += "${kind.title} over ${minutes ?: kind.minutes[1]} min"
                }
                w.endsWith("k") && w.dropLast(1).toIntOrNull() in 1000..10000 -> { val k = w.dropLast(1).toInt().coerceIn(2000, 9000); actions += QuickAction.Kelvin(ids, k); said += "%,d K".format(k) }
                number != null && next == "k" && number in 1000..10000 -> { i++; actions += QuickAction.Kelvin(ids, number.coerceIn(2000, 9000)); said += "%,d K".format(number.coerceIn(2000, 9000)) }
                number != null && number in 1..100 -> { actions += QuickAction.Brightness(ids, number); said += "$number%" }
                w in whites -> { actions += QuickAction.Kelvin(ids, whites.getValue(w)); said += "$w white" }
                w in colors -> { actions += QuickAction.Color(ids, colors.getValue(w)); said += w }
                w == "dim" -> { actions += QuickAction.Brightness(ids, 20); said += "20%" }
                w == "bright" || w == "full" || w == "max" -> { actions += QuickAction.Brightness(ids, 100); said += "100%" }
                else -> {
                    // An effect name may be two words ("focus breathe").
                    val two = next?.let { LiveEffectPreset.named(w + it) }
                    val preset = two ?: LiveEffectPreset.named(w) ?: return null
                    if (two != null) i++
                    actions += QuickAction.Effect(ids, preset); said += "${preset.title} effect"
                }
            }
            i++
        }
        return QuickSuggestion("$scopeName: ${said.joinToString(", ")}", "${ids.size} ${if (ids.size == 1) "light" else "lights"}", actions)
    }

    /** Every typed word starts a word of the name, in order: "bed" finds "Bedroom", "liv ro" finds "Living room". */
    private fun matches(name: String, phrase: List<String>): Boolean {
        val target = words(name)
        var at = 0
        for (p in phrase) {
            val found = (at until target.size).firstOrNull { target[it].startsWith(p) } ?: return false
            at = found + 1
        }
        return phrase.isNotEmpty()
    }
}
