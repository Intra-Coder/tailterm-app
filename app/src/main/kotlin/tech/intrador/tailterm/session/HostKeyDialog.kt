package tech.intrador.tailterm.session

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.window.DialogProperties
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.R
import tech.intrador.tailterm.theme.bodyMonospace
import tech.intrador.tailterm.theme.spacing

/**
 * Asks the owner to confirm the host key of a Machine with none published or remembered (a manual
 * Machine on first use) before any login attempt. A confirmed key is remembered.
 */
@Composable
fun HostKeyDialog(
    machine: Machine,
    hostKey: HostKey,
    onAccept: () -> Unit,
    onDecline: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = {},
        properties = DialogProperties(dismissOnBackPress = false, dismissOnClickOutside = false),
        title = { Text(stringResource(R.string.host_key_title)) },
        text = {
            // Scrolls so that the whole fingerprint is reachable at any font size.
            Column(
                Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.md),
            ) {
                Text(stringResource(R.string.host_key_message, machine.name, hostKey.algorithm))
                Surface(
                    color = MaterialTheme.colorScheme.surfaceContainerHighest,
                    contentColor = MaterialTheme.colorScheme.onSurface,
                    shape = MaterialTheme.shapes.medium,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    SelectionContainer(Modifier.padding(MaterialTheme.spacing.md)) {
                        Text(hostKey.fingerprint, style = MaterialTheme.typography.bodyMonospace)
                    }
                }
                Text(stringResource(R.string.host_key_remembered), style = MaterialTheme.typography.bodySmall)
            }
        },
        confirmButton = { TextButton(onClick = onAccept) { Text(stringResource(R.string.session_host_key_accept)) } },
        dismissButton = { TextButton(onClick = onDecline) { Text(stringResource(R.string.host_key_decline)) } },
    )
}

/**
 * Warns that [machine] presented a host key matching none pinned for it. The connection was
 * refused before any login, or ended at a re-exchange; there is no way to continue on it. The
 * only action, [onClose], labelled [closeLabel], leaves the screen that held the connection, so
 * the warning never comes back. [target] names the interrupted operation's destination, if known.
 */
@Composable
fun HostKeyMismatchDialog(
    machine: Machine,
    presented: HostKey,
    onClose: () -> Unit,
    closeLabel: String,
    target: String? = null,
) {
    AlertDialog(
        onDismissRequest = {},
        properties = DialogProperties(dismissOnBackPress = false, dismissOnClickOutside = false),
        title = { Text(stringResource(R.string.host_key_mismatch_title, machine.name)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.md)) {
                val message = if (target == null) {
                    stringResource(R.string.host_key_mismatch_message, machine.name, presented.algorithm)
                } else {
                    stringResource(R.string.host_key_mismatch_target_message, target, machine.name, presented.algorithm)
                }
                Text(message)
                Text(presented.fingerprint, style = MaterialTheme.typography.bodyMonospace)
                Text(stringResource(R.string.host_key_mismatch_advice), style = MaterialTheme.typography.bodySmall)
            }
        },
        confirmButton = { TextButton(onClick = onClose) { Text(closeLabel) } },
    )
}
