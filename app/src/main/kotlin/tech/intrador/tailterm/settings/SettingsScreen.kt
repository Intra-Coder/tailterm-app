package tech.intrador.tailterm.settings

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import tech.intrador.tailterm.R
import tech.intrador.tailterm.ScreenBackHandler
import tech.intrador.tailterm.theme.spacing

/**
 * The one pattern every settings screen follows: a top app bar with a back control, the
 * screen's [title] and Salvar, and a prompt before leaving with unsaved changes.
 *
 * The screen owns its draft and decides what [dirty] means; this scaffold owns leaving. Back and
 * the back control both go through the same check: while [saving] they do nothing, with [dirty]
 * changes they ask to discard or keep editing, and otherwise they call [onLeave]. A successful
 * save leaves through the caller, never through this prompt. System Back with nothing to save
 * or wait for is left to the caller, which must then leave as [onLeave] does.
 *
 * @param saveEnabled Whether Salvar can be pressed besides not [saving] (a draft still loading,
 *   say). Salvar stays where it is either way, so the bar doesn't shift.
 * @param actions Extra top-bar actions placed before Salvar (an overflow menu with "Restaurar
 *   padrão", for instance).
 * @param content The screen's body; apply the padding it receives, which clears the bar.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(
    title: String,
    dirty: Boolean,
    saving: Boolean,
    onSave: () -> Unit,
    onLeave: () -> Unit,
    modifier: Modifier = Modifier,
    saveEnabled: Boolean = true,
    actions: @Composable RowScope.() -> Unit = {},
    content: @Composable (PaddingValues) -> Unit,
) {
    var confirmingDiscard by rememberSaveable { mutableStateOf(false) }
    val requestLeave = {
        if (!saving) {
            if (dirty) confirmingDiscard = true else onLeave()
        }
    }
    // Clean and idle, Back is the caller's, so a predictive back gesture previews where it leads.
    ScreenBackHandler(enabled = saving || dirty, onBack = requestLeave)
    val topBarScroll = TopAppBarDefaults.pinnedScrollBehavior()
    Scaffold(
        modifier = modifier.nestedScroll(topBarScroll.nestedScrollConnection),
        topBar = {
            Box {
                TopAppBar(
                    title = {
                        Text(
                            title,
                            modifier = Modifier.padding(vertical = MaterialTheme.spacing.xs),
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                    },
                    navigationIcon = {
                        IconButton(onClick = requestLeave, enabled = !saving) {
                            Icon(
                                painterResource(R.drawable.session_symbol_arrow_back),
                                contentDescription = stringResource(R.string.settings_back),
                            )
                        }
                    },
                    actions = {
                        actions()
                        TextButton(onClick = onSave, enabled = saveEnabled && !saving) {
                            Text(stringResource(R.string.settings_save))
                        }
                    },
                    scrollBehavior = topBarScroll,
                )
                if (saving) {
                    LinearProgressIndicator(Modifier.fillMaxWidth().align(Alignment.BottomCenter))
                }
            }
        },
    ) { padding ->
        content(padding)
    }
    if (confirmingDiscard) {
        DiscardChangesDialog(
            onDiscard = {
                confirmingDiscard = false
                onLeave()
            },
            onKeepEditing = { confirmingDiscard = false },
        )
    }
}

@Composable
internal fun DiscardChangesDialog(onDiscard: () -> Unit, onKeepEditing: () -> Unit) {
    AlertDialog(
        onDismissRequest = onKeepEditing,
        title = { Text(stringResource(R.string.settings_discard_title)) },
        text = { Text(stringResource(R.string.settings_discard_text)) },
        confirmButton = { TextButton(onClick = onDiscard) { Text(stringResource(R.string.settings_discard)) } },
        dismissButton = { TextButton(onClick = onKeepEditing) { Text(stringResource(R.string.settings_keep)) } },
    )
}
