package tech.intrador.tailterm.remote

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.R
import tech.intrador.tailterm.VpnOffNotice
import tech.intrador.tailterm.theme.spacing
import tech.intrador.tailterm.vnc.VncCloseReason

/**
 * One visit to a Machine's remote screen. The ViewModel lives in the visit's own store so it
 * survives rotation and theme changes; leaving the screen or a real background stop closes the
 * session, and a password only lives in the masked dialog until it is sent or dismissed.
 */
@Composable
internal fun RemoteScreen(
    visit: RemoteVisit,
    sessions: RemoteSessionOpener,
    onLeave: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val factory = remember(visit) {
        viewModelFactory {
            initializer { RemoteViewModel(visit.machine, sessions) }
        }
    }
    val viewModel = remember(visit) {
        ViewModelProvider(visit.viewModelStore, factory).get("remote", RemoteViewModel::class.java)
    }
    val state by viewModel.state.collectAsState()
    val context = LocalContext.current
    val activity = remember(context) { context.findActivity() }
    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner, activity, viewModel) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP && activity?.isChangingConfigurations != true) {
                viewModel.onAppBackground()
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    fun leave() {
        viewModel.close()
        // This visit's store is not the Activity's: clearing it cannot disturb other screens.
        visit.viewModelStore.clear()
        onLeave()
    }

    var portDialogOpen by remember { mutableStateOf(false) }

    Scaffold(
        modifier = modifier,
        topBar = {
            RemoteTopBar(
                machine = state.machine,
                port = state.port,
                onBack = ::leave,
                onEditPort = { portDialogOpen = true },
            )
        },
    ) { contentPadding ->
        Box(Modifier.fillMaxSize().padding(contentPadding).consumeWindowInsets(contentPadding)) {
            when (val phase = state.phase) {
                RemotePhase.Connecting -> RemoteConnecting(
                    machine = state.machine,
                    port = state.port,
                    onCancel = viewModel::disconnect,
                )

                RemotePhase.PasswordRequired -> RemoteConnecting(
                    machine = state.machine,
                    port = state.port,
                    onCancel = viewModel::disconnect,
                    waitingForPassword = true,
                )

                is RemotePhase.Active -> RemoteViewer(
                    machine = state.machine,
                    phase = phase,
                    frame = state.frame,
                    viewModel = viewModel,
                )

                is RemotePhase.Ended -> RemoteEnded(
                    machine = state.machine,
                    port = state.port,
                    ended = phase,
                    onRetry = viewModel::retry,
                    onLeave = ::leave,
                )
            }
        }
    }

    if (state.phase is RemotePhase.PasswordRequired) {
        RemotePasswordDialog(
            machine = state.machine,
            onConnect = viewModel::submitPassword,
            onCancel = viewModel::disconnect,
        )
    }

    if (portDialogOpen) {
        RemotePortDialog(
            current = state.port,
            onApply = { text ->
                if (viewModel.applyPort(text)) {
                    portDialogOpen = false
                    true
                } else {
                    false
                }
            },
            onDismiss = { portDialogOpen = false },
        )
    }
}

private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun RemoteTopBar(
    machine: Machine,
    port: Int,
    onBack: () -> Unit,
    onEditPort: () -> Unit,
) {
    TopAppBar(
        title = {
            Column {
                Text(
                    stringResource(R.string.remote_title),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    stringResource(R.string.remote_subtitle, machine.name, port),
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
                    contentDescription = stringResource(R.string.remote_back),
                )
            }
        },
        actions = {
            IconButton(onClick = onEditPort) {
                Icon(
                    painterResource(R.drawable.ic_edit),
                    contentDescription = stringResource(R.string.remote_change_port),
                )
            }
        },
    )
}

@Composable
private fun RemoteConnecting(
    machine: Machine,
    port: Int,
    onCancel: () -> Unit,
    waitingForPassword: Boolean = false,
) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(MaterialTheme.spacing.xl)
            .semantics { liveRegion = LiveRegionMode.Polite },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        CircularProgressIndicator()
        Spacer(Modifier.height(MaterialTheme.spacing.lg))
        Text(
            if (waitingForPassword) stringResource(R.string.remote_password_waiting)
            else stringResource(R.string.remote_connecting, machine.name),
            style = MaterialTheme.typography.titleMedium,
            textAlign = TextAlign.Center,
        )
        if (!waitingForPassword) {
            Spacer(Modifier.height(MaterialTheme.spacing.sm))
            Text(
                stringResource(R.string.remote_connecting_supporting, port),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
            )
        }
        Spacer(Modifier.height(MaterialTheme.spacing.xl))
        OutlinedButton(
            onClick = onCancel,
            modifier = Modifier.heightIn(min = 48.dp),
        ) {
            Text(stringResource(R.string.remote_cancel))
        }
    }
}

private data class EndedNotice(
    val title: String,
    val message: String,
    val retryable: Boolean,
    val retryLabel: Int,
    val showTailscaleAction: Boolean = false,
)

@Composable
private fun endedNotice(machine: Machine, port: Int, ended: RemotePhase.Ended): EndedNotice =
    when (val reason = ended.reason) {
        VncCloseReason.ClosedByOwner -> EndedNotice(
            title = stringResource(
                if (ended.backgrounded) R.string.remote_ended_background_title
                else R.string.remote_ended_disconnected_title,
            ),
            message = stringResource(
                if (ended.backgrounded) R.string.remote_ended_background_message
                else R.string.remote_ended_disconnected_message,
                machine.name,
            ),
            retryable = true,
            retryLabel = R.string.remote_reconnect,
        )

        VncCloseReason.RouteUnavailable -> EndedNotice(
            title = stringResource(R.string.remote_ended_route_unavailable_title),
            message = stringResource(R.string.remote_ended_route_unavailable_message, machine.name),
            retryable = true,
            retryLabel = R.string.remote_retry,
            showTailscaleAction = true,
        )

        VncCloseReason.RouteUnverified -> EndedNotice(
            title = stringResource(R.string.remote_ended_route_unverified_title),
            message = stringResource(R.string.remote_ended_route_unverified_message, machine.name),
            retryable = true,
            retryLabel = R.string.remote_retry,
        )

        VncCloseReason.RouteLost -> EndedNotice(
            title = stringResource(R.string.remote_ended_route_lost_title),
            message = stringResource(R.string.remote_ended_route_lost_message, machine.name),
            retryable = true,
            retryLabel = R.string.remote_retry,
        )

        VncCloseReason.OutsideTailnet -> EndedNotice(
            title = stringResource(R.string.remote_ended_outside_tailnet_title),
            message = stringResource(R.string.remote_ended_outside_tailnet_message, machine.name),
            retryable = true,
            retryLabel = R.string.remote_retry,
        )

        is VncCloseReason.Unreachable -> EndedNotice(
            title = stringResource(R.string.remote_ended_unreachable_title),
            message = stringResource(R.string.remote_ended_unreachable_message, machine.name, port),
            retryable = true,
            retryLabel = R.string.remote_retry,
        )

        VncCloseReason.UnsupportedVersion -> EndedNotice(
            title = stringResource(R.string.remote_ended_unsupported_version_title),
            message = stringResource(R.string.remote_ended_unsupported_version_message, machine.name),
            retryable = false,
            retryLabel = R.string.remote_retry,
        )

        VncCloseReason.UnauthenticatedRefused -> EndedNotice(
            title = stringResource(R.string.remote_ended_unauthenticated_title),
            message = stringResource(R.string.remote_ended_unauthenticated_message, machine.name),
            retryable = false,
            retryLabel = R.string.remote_retry,
        )

        VncCloseReason.UnsupportedAuthentication -> EndedNotice(
            title = stringResource(R.string.remote_ended_unsupported_auth_title),
            message = stringResource(R.string.remote_ended_unsupported_auth_message, machine.name),
            retryable = false,
            retryLabel = R.string.remote_retry,
        )

        VncCloseReason.AuthenticationFailed -> EndedNotice(
            title = stringResource(R.string.remote_ended_authentication_failed_title),
            message = stringResource(R.string.remote_ended_authentication_failed_message, machine.name),
            retryable = true,
            retryLabel = R.string.remote_retry,
        )

        is VncCloseReason.UnsupportedEncoding -> EndedNotice(
            title = stringResource(R.string.remote_ended_unsupported_encoding_title),
            message = stringResource(R.string.remote_ended_unsupported_encoding_message, machine.name, reason.encoding),
            retryable = false,
            retryLabel = R.string.remote_retry,
        )

        is VncCloseReason.ProtocolError -> EndedNotice(
            title = stringResource(R.string.remote_ended_protocol_error_title),
            message = stringResource(R.string.remote_ended_protocol_error_message, machine.name),
            retryable = false,
            retryLabel = R.string.remote_retry,
        )

        is VncCloseReason.Dropped -> EndedNotice(
            title = stringResource(R.string.remote_ended_dropped_title),
            message = stringResource(R.string.remote_ended_dropped_message, machine.name),
            retryable = true,
            retryLabel = R.string.remote_retry,
        )
    }

@Composable
private fun RemoteEnded(
    machine: Machine,
    port: Int,
    ended: RemotePhase.Ended,
    onRetry: () -> Unit,
    onLeave: () -> Unit,
) {
    val notice = endedNotice(machine, port, ended)
    Box(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState()),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = MaterialTheme.spacing.xl, vertical = MaterialTheme.spacing.lg)
                .semantics { liveRegion = LiveRegionMode.Polite },
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.md),
        ) {
            Text(notice.title, style = MaterialTheme.typography.titleLarge, textAlign = TextAlign.Center)
            Text(
                notice.message,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
            )
            if (notice.showTailscaleAction) {
                VpnOffNotice(
                    machines = listOf(machine),
                    onRetry = onRetry,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            if (notice.retryable) {
                Button(
                    onClick = onRetry,
                    modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
                ) {
                    Text(stringResource(notice.retryLabel))
                }
            }
            OutlinedButton(
                onClick = onLeave,
                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
            ) {
                Text(stringResource(R.string.remote_leave))
            }
        }
    }
}

@Composable
private fun RemotePasswordDialog(
    machine: Machine,
    onConnect: (String) -> Unit,
    onCancel: () -> Unit,
) {
    // Deliberately remember, not rememberSaveable: no password survives recreation, navigation
    // or the dialog leaving composition. The ViewModel only receives it for the one call.
    var password by remember { mutableStateOf("") }
    var visible by remember { mutableStateOf(false) }

    fun submit() {
        if (password.isEmpty()) return
        val text = password
        password = ""
        onConnect(text)
    }

    fun cancel() {
        password = ""
        onCancel()
    }

    AlertDialog(
        onDismissRequest = ::cancel,
        title = { Text(stringResource(R.string.remote_password_title)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.md)) {
                Text(stringResource(R.string.remote_password_message, machine.name))
                OutlinedTextField(
                    value = password,
                    onValueChange = { password = it },
                    label = { Text(stringResource(R.string.remote_password_label)) },
                    singleLine = true,
                    visualTransformation = if (visible) VisualTransformation.None else PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(
                        keyboardType = KeyboardType.Password,
                        imeAction = ImeAction.Done,
                    ),
                    keyboardActions = KeyboardActions(onDone = { submit() }),
                    trailingIcon = {
                        IconButton(onClick = { visible = !visible }) {
                            Icon(
                                painterResource(if (visible) R.drawable.files_visibility_off else R.drawable.files_visibility),
                                contentDescription = stringResource(
                                    if (visible) R.string.remote_password_hide else R.string.remote_password_show,
                                ),
                            )
                        }
                    },
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        },
        confirmButton = {
            Button(
                onClick = ::submit,
                enabled = password.isNotEmpty(),
                modifier = Modifier.heightIn(min = 48.dp),
            ) {
                Text(stringResource(R.string.remote_password_connect))
            }
        },
        dismissButton = {
            TextButton(
                onClick = ::cancel,
                modifier = Modifier.heightIn(min = 48.dp),
            ) {
                Text(stringResource(R.string.remote_password_cancel))
            }
        },
    )
}

@Composable
private fun RemotePortDialog(
    current: Int,
    onApply: (String) -> Boolean,
    onDismiss: () -> Unit,
) {
    var text by remember(current) { mutableStateOf(current.toString()) }
    var invalid by remember { mutableStateOf(false) }

    fun confirmPort() {
        if (!onApply(text)) invalid = true
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.remote_port_title)) },
        text = {
            OutlinedTextField(
                value = text,
                onValueChange = {
                    text = it
                    invalid = false
                },
                label = { Text(stringResource(R.string.remote_port_label)) },
                supportingText = {
                    Text(
                        stringResource(
                            if (invalid) R.string.remote_port_invalid else R.string.remote_port_supporting,
                        ),
                    )
                },
                isError = invalid,
                singleLine = true,
                keyboardOptions = KeyboardOptions(
                    keyboardType = KeyboardType.Number,
                    imeAction = ImeAction.Done,
                ),
                keyboardActions = KeyboardActions(onDone = { confirmPort() }),
                modifier = Modifier.fillMaxWidth(),
            )
        },
        confirmButton = {
            Button(
                onClick = ::confirmPort,
                modifier = Modifier.heightIn(min = 48.dp),
            ) {
                Text(stringResource(R.string.remote_port_apply))
            }
        },
        dismissButton = {
            TextButton(
                onClick = onDismiss,
                modifier = Modifier.heightIn(min = 48.dp),
            ) {
                Text(stringResource(R.string.remote_port_cancel))
            }
        },
    )
}
