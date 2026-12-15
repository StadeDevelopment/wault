package net.wault.ui.screens

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import net.wault.licenses.OpenSourceComponent
import net.wault.licenses.OpenSourceInventory
import net.wault.licenses.OpenSourceLicenses
import net.wault.ui.components.SettingsGroup
import net.wault.ui.components.SettingsRow
import net.wault.ui.i18n.LocalStrings

private sealed interface LicenseInventoryState {
    data object Loading : LicenseInventoryState
    data object Unavailable : LicenseInventoryState
    data class Ready(val inventory: OpenSourceInventory) : LicenseInventoryState
}

@Composable
internal fun OpenSourceLicensesSection() {
    val strings = LocalStrings.current
    var state by remember { mutableStateOf<LicenseInventoryState>(LicenseInventoryState.Loading) }
    LaunchedEffect(Unit) {
        state = runCatching { OpenSourceLicenses.loadInventory() }
            .fold({ LicenseInventoryState.Ready(it) }, { LicenseInventoryState.Unavailable })
    }
    when (val current = state) {
        LicenseInventoryState.Loading -> LicenseNote(strings.loading)
        LicenseInventoryState.Unavailable -> LicenseNote(strings.openSourceLicensesUnavailable)
        is LicenseInventoryState.Ready -> LicenseInventoryList(current.inventory.entries)
    }
}

@Composable
private fun LicenseNote(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.bodyMedium,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(horizontal = 28.dp, vertical = 16.dp)
    )
}

@Composable
private fun LicenseInventoryList(entries: List<OpenSourceComponent>) {
    val strings = LocalStrings.current
    val expanded = remember { mutableStateMapOf<String, Boolean>() }
    LicenseNote(strings.openSourceLicensesIntro)
    SettingsGroup {
        entries.forEach { entry ->
            row {
                val open = expanded[entry.coordinate] == true
                SettingsRow(
                    title = entry.name,
                    subtitle = entry.license,
                    modifier = Modifier.semantics {
                        stateDescription = if (open) strings.openSourceLicensesExpanded else strings.openSourceLicensesCollapsed
                    },
                    onClick = { expanded[entry.coordinate] = !open }
                )
            }
            if (expanded[entry.coordinate] == true) {
                row { LicenseDetails(entry) }
            }
        }
    }
}

@Composable
private fun LicenseDetails(entry: OpenSourceComponent) {
    val strings = LocalStrings.current
    val texts = remember(entry.coordinate) { mutableStateMapOf<String, String?>() }
    LaunchedEffect(entry.coordinate) {
        entry.texts.forEach { digest ->
            texts[digest] = runCatching { OpenSourceLicenses.loadText(digest) }.getOrNull()
        }
    }
    SelectionContainer {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 12.dp)
        ) {
            Text(entry.coordinate, style = MaterialTheme.typography.labelMedium)
            entry.attribution?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
            entry.source?.let { Text("${strings.openSourceLicensesSource}: $it", style = MaterialTheme.typography.bodySmall) }
            entry.texts.forEach { digest ->
                Text(
                    text = strings.openSourceLicensesText,
                    style = MaterialTheme.typography.titleSmall,
                    modifier = Modifier.padding(top = 12.dp).semantics { heading() }
                )
                Text(
                    text = texts[digest] ?: if (digest in texts) strings.openSourceLicensesUnavailable else strings.loading,
                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}
