package tech.intrador.tailterm.session

import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import tech.intrador.tailterm.ExtraKeysLayout
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.R
import tech.intrador.tailterm.VpnOffNotice
import tech.intrador.tailterm.theme.spacing

/**
 * One Session on screen: the terminal and the host key prompt or the end notice.
 *
 * The terminal fills the space left by the system bars and the keyboard, so rotating the phone
 * or showing the keyboard resizes it and the emulator reports the new size to the Session.
 */
@Composable
internal fun TerminalScreen(
    active: ActiveSession,
    controls: TerminalControls,
    extraKeys: ExtraKeysLayout,
    onAcceptHostKey: () -> Unit,
    onDeclineHostKey: () -> Unit,
    onApprovalOpened: () -> Unit,
    onCancelApproval: () -> Unit,
    onReconnect: () -> Unit,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val phase = active.phase
    Column(
        modifier = modifier
            .fillMaxSize()
            .background(SessionScheme.terminalBackground),
    ) {
        Box(Modifier.weight(1f).fillMaxWidth()) {
            key(active.emulator) {
                TerminalWithExtraKeys(
                    active = active,
                    controls = controls,
                    extraKeys = extraKeys,
                    modifier = Modifier.fillMaxSize(),
                )
            }
            if (phase is SessionPhase.Connecting) {
                ConnectingNotice(active.machine, onClose)
            }
        }
        if (phase is SessionPhase.AwaitingApproval) {
            ApprovalPanel(phase, onOpened = onApprovalOpened, onCancel = onCancelApproval)
        }
        if (phase is SessionPhase.Ended) {
            if (phase.reason == CloseReason.VpnOff) {
                Surface(color = MaterialTheme.colorScheme.errorContainer, modifier = Modifier.fillMaxWidth()) {
                    Column(
                        Modifier.fillMaxWidth()
                            .semantics { liveRegion = LiveRegionMode.Polite }
                            .padding(horizontal = MaterialTheme.spacing.md, vertical = MaterialTheme.spacing.xs),
                    ) {
                        VpnOffNotice(listOf(active.machine), onReconnect)
                        Row(horizontalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.sm)) {
                            EndedActions(onReconnect, onClose)
                        }
                    }
                }
            } else {
                EndedNotice(active, phase.reason, onReconnect, onClose)
            }
        }
    }
    if (phase is SessionPhase.ConfirmHostKey) {
        HostKeyDialog(
            machine = active.machine,
            hostKey = phase.hostKey,
            onAccept = onAcceptHostKey,
            onDecline = onDeclineHostKey,
        )
    }
}

/**
 * The terminal area while the Session connects: never a blank screen, and a way out of a slow
 * login. Drawn in the Session's fixed dark scheme — the terminal's own surface — so it reads the
 * same under either system mode; Cancelar closes the tab and stops the attempt. It covers the
 * terminal but not the host key prompt or the Approval panel: those phases replace Connecting on
 * the Session's own state.
 */
@Composable
private fun ConnectingNotice(machine: Machine, onClose: () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(SessionScheme.terminalBackground)
            // Touches land on the notice, not on the terminal it covers.
            .pointerInput(Unit) {
                awaitEachGesture {
                    awaitFirstDown(requireUnconsumed = false)
                    while (true) {
                        val event = awaitPointerEvent()
                        event.changes.forEach { it.consume() }
                        if (event.changes.none { it.pressed }) break
                    }
                }
            }
            .semantics { liveRegion = LiveRegionMode.Polite }
            .padding(MaterialTheme.spacing.xl),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        CircularProgressIndicator(color = SessionScheme.accent)
        Text(
            text = stringResource(R.string.session_connecting, machine.name),
            color = SessionScheme.terminalForeground,
            style = MaterialTheme.typography.bodyLarge,
            textAlign = TextAlign.Center,
            modifier = Modifier.padding(top = MaterialTheme.spacing.lg),
        )
        Button(
            onClick = onClose,
            colors = ButtonDefaults.buttonColors(
                containerColor = SessionScheme.surfaceContainerHigh,
                contentColor = SessionScheme.keyForeground,
            ),
            modifier = Modifier.padding(top = MaterialTheme.spacing.lg),
        ) {
            Text(stringResource(R.string.session_connecting_cancel))
        }
    }
}

/**
 * The actions an ended Session offers next to its reason, on its app-theme panel: Reconectar
 * starts a new attempt in the same tab, Fechar aba closes it.
 */
@Composable
private fun EndedActions(onReconnect: () -> Unit, onClose: () -> Unit) {
    Button(onClick = onReconnect) {
        Text(stringResource(R.string.session_reconnect))
    }
    TextButton(onClick = onClose) {
        Text(stringResource(R.string.session_close_tab))
    }
}

@Composable
private fun EndedNotice(active: ActiveSession, reason: CloseReason, onReconnect: () -> Unit, onClose: () -> Unit) {
    var showDetails by remember(reason) { mutableStateOf(false) }
    val machine = active.machine
    Surface(color = MaterialTheme.colorScheme.errorContainer, modifier = Modifier.fillMaxWidth()) {
        Column(
            Modifier.semantics { liveRegion = LiveRegionMode.Polite }
                .padding(horizontal = MaterialTheme.spacing.md, vertical = MaterialTheme.spacing.xs),
        ) {
            Text(
                text = stringResource(R.string.session_ended, closeReasonText(reason)),
                style = MaterialTheme.typography.bodySmall,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.sm)) {
                if (reason is CloseReason.HostKeyMismatch) {
                    TextButton(onClick = { showDetails = true }) {
                        Text(stringResource(R.string.session_end_details))
                    }
                }
                EndedActions(onReconnect, onClose)
            }
        }
    }
    if (reason is CloseReason.HostKeyMismatch && showDetails) {
        AlertDialog(
            onDismissRequest = { showDetails = false },
            title = { Text(stringResource(R.string.host_key_mismatch_title, machine.name)) },
            text = {
                Column {
                    Text(stringResource(R.string.host_key_mismatch_message, machine.name, reason.presented.algorithm))
                    Text(reason.presented.fingerprint)
                    Text(stringResource(R.string.host_key_mismatch_advice))
                }
            },
            confirmButton = {
                TextButton(onClick = { showDetails = false }) { Text(stringResource(R.string.session_dismiss_details)) }
            },
        )
    }
}

@Composable
fun closeReasonText(reason: CloseReason): String = when (reason) {
    is CloseReason.RemoteExit -> stringResource(R.string.reason_remote_exit, reason.status)
    is CloseReason.RemoteSignal -> stringResource(R.string.reason_remote_signal, reason.signal)
    is CloseReason.Dropped -> stringResource(R.string.reason_dropped)
    CloseReason.VpnOff -> stringResource(R.string.vpn_off)
    CloseReason.OutsideTailnet -> stringResource(R.string.reason_outside_tailnet)
    is CloseReason.Unreachable -> stringResource(R.string.reason_unreachable)
    is CloseReason.HostKeyDeclined -> stringResource(R.string.reason_host_key_declined)
    is CloseReason.HostKeyMismatch -> stringResource(R.string.reason_host_key_mismatch)
    is CloseReason.LoginRefused -> stringResource(R.string.reason_login_refused)
    is CloseReason.PolicyDenied -> stringResource(R.string.reason_policy_denied)
    CloseReason.LoginUserRequired -> stringResource(R.string.reason_login_user_required)
    is CloseReason.UnknownLoginUser -> stringResource(R.string.reason_unknown_login_user)
    is CloseReason.ApprovalDenied -> stringResource(R.string.reason_approval_denied)
    is CloseReason.ApprovalExpired -> stringResource(R.string.reason_approval_expired)
    is CloseReason.ClosedByOwner -> stringResource(R.string.reason_closed_by_owner)
}
