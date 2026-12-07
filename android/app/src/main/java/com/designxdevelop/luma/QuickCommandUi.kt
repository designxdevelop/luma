package com.designxdevelop.luma

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import com.designxdevelop.luma.core.QuickCommand
import com.designxdevelop.luma.core.QuickSuggestion

/** Type what you want ("office 40%", "bed off", "all warm", "sleep 15"); the top row runs on Go. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun QuickCommandSheet(store: HomeStore, onDismiss: () -> Unit) {
    var query by remember { mutableStateOf("") }
    val focus = remember { FocusRequester() }
    val suggestions = QuickCommand.suggest(query, store.devices, store.home.scenes)
    fun run(s: QuickSuggestion) { store.runQuick(s); onDismiss() }
    ModalBottomSheet(onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 16.dp)) {
            OutlinedTextField(query, { query = it.take(80) }, Modifier.fillMaxWidth().focusRequester(focus), singleLine = true,
                label = { Text("Quick command") }, placeholder = { Text("office 40%, bed off, all warm, sleep 15") },
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go), keyboardActions = KeyboardActions(onGo = { suggestions.firstOrNull()?.let(::run) }))
            LaunchedEffect(Unit) { focus.requestFocus() }
            if (suggestions.isEmpty()) Text(if (store.devices.none { it.isLight }) "No lights yet." else "Try a room or light, then on, off, a percent, a color, warm or cool, 2700k, an effect, or sleep 15.",
                Modifier.padding(vertical = 16.dp), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            LazyColumn(Modifier.heightIn(max = 360.dp)) {
                items(suggestions, key = { it.id }) { s ->
                    Column(Modifier.fillMaxWidth().clickable(onClickLabel = "Run") { run(s) }.heightIn(min = 56.dp).padding(vertical = 8.dp)) {
                        Text(s.title, fontWeight = FontWeight.SemiBold)
                        Text(s.detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }
    }
}
