package tech.intrador.tailterm.session

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import tech.intrador.tailterm.ExtraKeysLayout
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.R

@Composable
fun SessionTabsScreen(
    tabs: List<SessionRegistry.Tab>,
    current: SessionRegistry.Tab,
    onSelect: (SessionRegistry.Tab) -> Unit,
    onMachines: () -> Unit,
    onReconnect: () -> Unit,
    onClose: () -> Unit,
    onCancelApproval: () -> Unit,
    onFiles: (Machine) -> Unit,
    extraKeys: ExtraKeysLayout,
    onExtraKeys: () -> Unit,
) {
    val session = current.session
    val active by key(current.id) { session.active.collectAsState() }
    val context = LocalContext.current
    val controls = remember(current.id) { TerminalControls() }
    var confirmingClose by key(current.id) { rememberSaveable { mutableStateOf(false) } }
    Column(Modifier.fillMaxSize().background(SessionScheme.terminalBackground).windowInsetsPadding(WindowInsets.safeDrawing)) {
        SessionToolbar(
            tabs = tabs,
            current = current,
            active = active,
            onSelect = onSelect,
            onCopyScreen = { controls.copyScreen(context) },
            onPaste = { active?.let { controls.requestPaste(context, it) } },
            onMachines = onMachines,
            onDisconnect = {
                if (session.active.value?.phase is SessionPhase.Connecting) onClose()
                else session.disconnect()
            },
            onReconnect = onReconnect,
            onClose = {
                val latest = session.active.value
                if (latest?.phase is SessionPhase.Connected && !latest.machine.autoTmux) {
                    confirmingClose = true
                } else {
                    onClose()
                }
            },
            onFiles = onFiles,
            onExtraKeys = onExtraKeys,
        )
        key(current.id) {
            active?.let {
                TerminalScreen(
                    active = it,
                    controls = controls,
                    extraKeys = extraKeys,
                    onAcceptHostKey = session::acceptHostKey,
                    onDeclineHostKey = session::declineHostKey,
                    onApprovalOpened = session::approvalOpened,
                    onCancelApproval = onCancelApproval,
                    onReconnect = onReconnect,
                    onClose = onClose,
                    modifier = Modifier.weight(1f),
                )
            }
        }
    }
    if (confirmingClose) {
        val buttonColors = ButtonDefaults.textButtonColors(contentColor = SessionScheme.accent)
        AlertDialog(
            onDismissRequest = { confirmingClose = false },
            containerColor = SessionScheme.surfaceContainerHigh,
            titleContentColor = SessionScheme.barForeground,
            textContentColor = SessionScheme.barForeground,
            title = { Text(stringResource(R.string.session_close_tab_title)) },
            text = { Text(stringResource(R.string.session_close_tab_warning, current.machine.name)) },
            dismissButton = {
                TextButton(
                    onClick = { confirmingClose = false },
                    modifier = Modifier.heightIn(min = 48.dp),
                    colors = buttonColors,
                ) {
                    Text(stringResource(R.string.session_close_tab_cancel))
                }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmingClose = false
                        onClose()
                    },
                    modifier = Modifier.heightIn(min = 48.dp),
                    colors = buttonColors,
                ) {
                    Text(stringResource(R.string.session_close_tab))
                }
            },
        )
    }
}
