package tech.intrador.tailterm.files

import androidx.compose.foundation.layout.Column
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconToggleButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.R

/** Whether the owner can list folders now: a connection is open and nothing blocks it. */
internal val FileBrowserState.canBrowse: Boolean
    get() = !connecting && accessProblem == null

/**
 * The File browser's own top bar, in place of the platform one the activity hides. The arrow
 * does what the system's Back does; the close control leaves the visit in one tap from any depth
 * and stays available while the connection opens. The eye shows the current state: open while
 * hidden files are listed, struck out while they are not.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun FilesTopBar(
    machine: Machine,
    state: FileBrowserState,
    onBack: () -> Unit,
    onClose: () -> Unit,
    onToggleHidden: () -> Unit,
) {
    TopAppBar(
        title = {
            Column {
                Text(stringResource(R.string.files_nav_title), maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(
                    machine.name,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        },
        navigationIcon = {
            IconButton(onClick = onBack) {
                Icon(
                    painterResource(R.drawable.session_symbol_arrow_back),
                    contentDescription = stringResource(R.string.files_nav_back),
                )
            }
        },
        actions = {
            val hiddenState = stringResource(
                if (state.showHidden) R.string.files_nav_hidden_shown else R.string.files_nav_hidden_not_shown,
            )
            IconToggleButton(
                checked = state.showHidden,
                onCheckedChange = { onToggleHidden() },
                enabled = state.canBrowse,
                modifier = Modifier.semantics { stateDescription = hiddenState },
            ) {
                Icon(
                    painterResource(if (state.showHidden) R.drawable.files_visibility else R.drawable.files_visibility_off),
                    contentDescription = stringResource(R.string.files_nav_hidden),
                )
            }
            IconButton(onClick = onClose) {
                Icon(
                    painterResource(R.drawable.ic_close),
                    contentDescription = stringResource(R.string.files_nav_close),
                )
            }
        },
    )
}
