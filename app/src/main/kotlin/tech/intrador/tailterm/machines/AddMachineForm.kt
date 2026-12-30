package tech.intrador.tailterm.machines

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import java.io.IOException
import kotlinx.coroutines.launch
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.R

/** The add-Machine form in a bottom sheet, which slides away once the Machine is on the list. */
@Composable
@OptIn(ExperimentalMaterial3Api::class)
internal fun AddMachineSheet(
    onAdd: suspend (String) -> Boolean,
    onClose: () -> Unit,
    legacyLoginUsers: Boolean,
) {
    val sheetState = rememberMachineSheetState()
    val scope = rememberCoroutineScope()
    // Saved, because a recreation cancels the slide: the new sheet has nothing left to show.
    var closing by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(Unit) { if (closing) onClose() }
    val close: () -> Unit = {
        closing = true
        scope.launch { sheetState.hide() }.invokeOnCompletion {
            // Still visible when a touch stopped the slide: the sheet stays open.
            if (sheetState.isVisible) closing = false else onClose()
        }
    }
    MachineSheet(
        title = stringResource(R.string.add_machine_title),
        state = sheetState,
        onDismiss = onClose,
    ) {
        AddMachineForm(onAdd = onAdd, onCancel = close, onAdded = close, legacyLoginUsers = legacyLoginUsers)
    }
}

/**
 * Adds a Machine no Seed reports, by tailnet name or 100.x address. [onAdd] returns false when the
 * entry is neither; the form then says so and keeps the text. [onAdded] follows a successful add.
 */
@Composable
private fun AddMachineForm(
    onAdd: suspend (String) -> Boolean,
    onCancel: () -> Unit,
    onAdded: () -> Unit,
    legacyLoginUsers: Boolean,
) {
    var entry by rememberSaveable { mutableStateOf("") }
    var error by rememberSaveable { mutableStateOf<Int?>(null) }
    // Not saved: a recreated screen cancels the add, and adding again is harmless.
    var adding by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val canAdd = entry.isNotBlank() && !adding
    val submit = {
        if (canAdd) {
            adding = true
            scope.launch {
                error = try {
                    if (onAdd(entry)) {
                        entry = ""
                        onAdded()
                        null
                    } else {
                        R.string.add_machine_invalid
                    }
                } catch (_: IOException) {
                    R.string.add_machine_storage_error
                } finally {
                    adding = false
                }
            }
        }
    }
    OutlinedTextField(
        value = entry,
        onValueChange = {
            entry = it
            error = null
        },
        label = { Text(stringResource(R.string.add_machine_label)) },
        supportingText = {
            Text(when {
                error != null -> stringResource(checkNotNull(error))
                legacyLoginUsers -> stringResource(R.string.add_machine_hint, Machine.DEFAULT_LOGIN_USER)
                else -> stringResource(R.string.add_machine_hint_no_login)
            })
        },
        isError = error != null,
        singleLine = true,
        shape = MaterialTheme.shapes.medium,
        keyboardOptions = KeyboardOptions(
            keyboardType = KeyboardType.Uri,
            autoCorrectEnabled = false,
            imeAction = ImeAction.Done,
        ),
        keyboardActions = KeyboardActions(onDone = { submit() }),
        modifier = Modifier.fillMaxWidth(),
    )
    SheetActions(
        cancel = stringResource(R.string.machine_options_cancel),
        onCancel = onCancel,
        confirm = stringResource(R.string.add_machine_button),
        onConfirm = submit,
        confirmEnabled = canAdd,
    )
}
