package tech.intrador.tailterm.machines

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CornerSize
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.ModalBottomSheetProperties
import androidx.compose.material3.SheetState
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import tech.intrador.tailterm.AppNotices
import tech.intrador.tailterm.theme.spacing

/**
 * The state of a [MachineSheet], which opens fully or not at all. [mayHide] is asked each time the
 * sheet is about to hide — by a swipe, the scrim, the drag handle, TalkBack or the app itself —
 * and must stay the same instance across recompositions, since the state is rebuilt with it.
 */
@Composable
@OptIn(ExperimentalMaterial3Api::class)
internal fun rememberMachineSheetState(mayHide: (SheetValue) -> Boolean = AlwaysHide): SheetState =
    rememberBottomSheetState(
        initialValue = SheetValue.Hidden,
        enabledValues = SheetValues,
        confirmValueChange = mayHide,
    )

@OptIn(ExperimentalMaterial3Api::class)
private val SheetValues = setOf(SheetValue.Hidden, SheetValue.Expanded)

@OptIn(ExperimentalMaterial3Api::class)
private val AlwaysHide: (SheetValue) -> Boolean = { true }

/**
 * The frame of the Machine list's two sheets: [title], then [content], all scrolling as one so
 * every control is reachable above the keyboard, which the sheet's own insets make room for.
 *
 * Show it outside [tech.intrador.tailterm.ScreenTransitions]: a sheet is a window of its own, and
 * inside a transition its Back handler would listen to the activity's window instead.
 *
 * @param backDismisses Whether system Back closes the sheet; false while [content] handles it.
 */
@Composable
@OptIn(ExperimentalMaterial3Api::class)
internal fun MachineSheet(
    title: String,
    state: SheetState,
    onDismiss: () -> Unit,
    backDismisses: Boolean = true,
    content: @Composable () -> Unit,
) {
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = state,
        shape = MaterialTheme.shapes.large.copy(bottomStart = CornerSize(0.dp), bottomEnd = CornerSize(0.dp)),
        properties = ModalBottomSheetProperties(shouldDismissOnBackPress = backDismisses),
    ) {
        Column(
            modifier = Modifier
                .weight(1f, fill = false)
                .verticalScroll(rememberScrollState())
                .padding(start = MaterialTheme.spacing.lg, end = MaterialTheme.spacing.lg, bottom = MaterialTheme.spacing.lg),
            verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.lg),
        ) {
            Text(title, style = MaterialTheme.typography.titleLarge, modifier = Modifier.semantics { heading() })
            content()
        }
        // The sheet's window covers the snackbar the app draws, so it shows it itself: under the
        // content, never over a field.
        AppNotices()
    }
}

/** The sheet's closing row: Cancelar, then the action that completes it. */
@Composable
internal fun SheetActions(
    cancel: String,
    onCancel: () -> Unit,
    confirm: String,
    onConfirm: () -> Unit,
    confirmEnabled: Boolean,
    cancelEnabled: Boolean = true,
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.sm, Alignment.End),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        TextButton(onClick = onCancel, enabled = cancelEnabled) { Text(cancel) }
        Button(onClick = onConfirm, enabled = confirmEnabled) { Text(confirm) }
    }
}
