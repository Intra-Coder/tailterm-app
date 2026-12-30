package tech.intrador.tailterm.machines

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import java.io.IOException
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.MachineOptions
import tech.intrador.tailterm.R
import tech.intrador.tailterm.sameChoiceAs
import tech.intrador.tailterm.settings.DiscardChangesDialog
import tech.intrador.tailterm.shownAddress
import tech.intrador.tailterm.theme.spacing
import tech.intrador.tailterm.theme.tailtermSwitchColors

/**
 * [machine]'s options in a bottom sheet: its address, Login user and tmux choice, and, for a
 * manual Machine, its removal, which the owner confirms before [onRemove].
 *
 * Every way out but Salvar — a swipe, the scrim, Back, Cancelar — asks before discarding changes,
 * and none of them works while saving. The removal prompt says how many Sessions it closes
 * ([openSessionCount]). [onClose] follows once the sheet has slid away, or at once
 * after a removal.
 *
 * [save] starts a save that outlives this sheet and reports through [saves], so a rotation neither
 * stops the write nor hides its outcome.
 */
@Composable
@OptIn(ExperimentalMaterial3Api::class)
fun MachineOptionsSheet(
    machine: Machine,
    openSessionCount: Int,
    load: suspend () -> MachineOptions,
    saves: StateFlow<OptionsSave?>,
    save: (MachineOptions) -> Unit,
    onRemove: () -> Unit,
    onClose: () -> Unit,
    defaultLoginUser: String?,
    focusLogin: Boolean,
) {
    // [loaded] is what the store holds; the draft differs from it while the owner has edits. Both
    // survive a configuration change, and a restored draft is not overwritten by a fresh load.
    var loaded by rememberSaveable(stateSaver = savedOptions) { mutableStateOf<MachineOptions?>(null) }
    var draft by rememberSaveable(stateSaver = savedOptions) { mutableStateOf<MachineOptions?>(null) }
    val lastSave by saves.collectAsState()
    val saving = lastSave == OptionsSave.Running
    // The sheet is sliding back up after a swipe that an edit stopped from closing it.
    var restoring by remember { mutableStateOf(false) }
    var focusedLogin by rememberSaveable { mutableStateOf(false) }
    var loginError by rememberSaveable { mutableStateOf(false) }
    var loadFailed by remember { mutableStateOf(false) }
    var confirmingDiscard by rememberSaveable { mutableStateOf(false) }
    var confirmingRemoval by rememberSaveable { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(Unit) {
        if (draft != null) return@LaunchedEffect
        try {
            load().let {
                loaded = it
                draft = it
            }
        } catch (_: IOException) {
            loadFailed = true
        }
    }

    val loginRequired = focusLogin || defaultLoginUser == null
    fun submit() {
        val options = draft ?: return
        val saveState = saves.value
        if (saveState == OptionsSave.Running || saveState is OptionsSave.Done) return
        if (loginRequired && options.loginUserOverride.isNullOrBlank()) {
            loginError = true
            return
        }
        save(options)
    }

    fun dirty(): Boolean {
        val edited = draft ?: return false
        return loaded?.sameChoiceAs(edited) == false
    }

    // Remembered once and reading the state itself, not a value of some composition: closing right
    // after a save or a discard must see that nothing is left to lose.
    val mayHide = remember {
        { value: SheetValue ->
            when {
                value != SheetValue.Hidden -> true
                saves.value == OptionsSave.Running || restoring -> false
                dirty() -> {
                    confirmingDiscard = true
                    false
                }
                else -> true
            }
        }
    }
    val sheetState = rememberMachineSheetState(mayHide)

    /** A sheet already on its way out takes no edits: one would stop it halfway, off the screen. */
    fun edit(options: MachineOptions) {
        if (sheetState.targetValue != SheetValue.Hidden) draft = options
    }

    fun close() {
        // Cancelled by a recreation, it leaves the closing to the new sheet, which still finds the save.
        scope.launch { sheetState.hide() }.invokeOnCompletion { if (it == null && !sheetState.isVisible) onClose() }
    }

    fun requestClose() {
        if (mayHide(SheetValue.Hidden)) close()
    }

    // Saved while the sheet was being recreated, or as it slid away: nothing is left to show.
    val savedBefore = remember { saves.value is OptionsSave.Done }
    LaunchedEffect(lastSave) {
        val done = lastSave as? OptionsSave.Done ?: return@LaunchedEffect
        loaded = done.options
        if (savedBefore) onClose() else close()
    }

    MachineSheet(
        title = stringResource(R.string.machine_options_title, machine.name),
        state = sheetState,
        // The sheet can call this without having hidden; what it holds decides, not the call.
        onDismiss = { if (!saving && !dirty()) onClose() },
        backDismisses = !saving && !dirty(),
    ) {
        // A refused Back would leave Material's sheet shrunk by the gesture, so it never gets one.
        BackHandler(enabled = saving || dirty(), onBack = ::requestClose)
        // The first reported address is what a Session dials; a manual Machine has what the owner
        // typed. The card on the list shows it too, but only here can it be selected and copied.
        Column {
            Text(
                stringResource(R.string.machine_options_address),
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            SelectionContainer {
                Text(machine.shownAddress, style = MaterialTheme.typography.bodyLarge)
            }
        }
        val options = draft
        if (options != null) {
            val loginFocus = remember { FocusRequester() }
            val window = LocalWindowInfo.current
            val keyboard = LocalSoftwareKeyboardController.current
            LaunchedEffect(focusLogin, window) {
                if (focusLogin && !focusedLogin) {
                    snapshotFlow { sheetState.isVisible && window.isWindowFocused }.first { it }
                    if (loginFocus.requestFocus()) {
                        focusedLogin = true
                        withFrameNanos { }
                        keyboard?.show()
                    }
                }
            }
            OutlinedTextField(
                value = options.loginUserOverride.orEmpty(),
                onValueChange = {
                    loginError = false
                    edit(options.copy(loginUserOverride = it))
                },
                label = { Text(stringResource(R.string.machine_options_login)) },
                supportingText = {
                    Text(
                        if (loginRequired) stringResource(R.string.machine_options_login_required)
                        else stringResource(R.string.machine_options_login_default, defaultLoginUser),
                    )
                },
                enabled = !saving,
                isError = loginError,
                singleLine = true,
                shape = MaterialTheme.shapes.medium,
                keyboardOptions = KeyboardOptions(
                    capitalization = KeyboardCapitalization.None,
                    autoCorrectEnabled = false,
                    imeAction = if (focusLogin) ImeAction.Done else ImeAction.Default,
                ),
                keyboardActions = if (focusLogin) KeyboardActions(onDone = { submit() }) else KeyboardActions.Default,
                modifier = Modifier.fillMaxWidth().focusRequester(loginFocus),
            )
            TmuxItem(options.autoTmux, enabled = !saving, onChange = { edit(options.copy(autoTmux = it)) })
        } else if (!loadFailed) {
            CircularProgressIndicator()
        }
        val failure = when {
            options == null -> R.string.machine_options_load_failed.takeIf { loadFailed }
            else -> R.string.machine_options_save_failed.takeIf { lastSave is OptionsSave.Failed }
        }
        if (failure != null) {
            Text(
                stringResource(failure),
                color = MaterialTheme.colorScheme.error,
            )
        }
        if (machine.manual) {
            Button(
                onClick = { confirmingRemoval = true },
                enabled = !saving,
                colors = ButtonDefaults.buttonColors(
                    containerColor = MaterialTheme.colorScheme.errorContainer,
                    contentColor = MaterialTheme.colorScheme.onErrorContainer,
                ),
                modifier = Modifier.fillMaxWidth(),
            ) { Text(stringResource(R.string.machine_options_remove)) }
        }
        if (saving) LinearProgressIndicator(Modifier.fillMaxWidth())
        SheetActions(
            cancel = stringResource(R.string.machine_options_cancel),
            onCancel = ::requestClose,
            cancelEnabled = !saving,
            confirm = stringResource(R.string.settings_save),
            confirmEnabled = options != null && !saving,
            onConfirm = ::submit,
        )
    }
    // After the sheet, so their windows open over its own.
    if (confirmingDiscard) {
        DiscardChangesDialog(
            onDiscard = {
                confirmingDiscard = false
                draft = loaded
                close()
            },
            onKeepEditing = {
                confirmingDiscard = false
                restoring = true
                scope.launch {
                    try {
                        sheetState.expand()
                    } finally {
                        restoring = false
                    }
                }
            },
        )
    }
    if (confirmingRemoval) {
        RemoveMachineDialog(
            machine = machine,
            openSessionCount = openSessionCount,
            onConfirm = {
                confirmingRemoval = false
                onRemove()
                // At once: a recreation while it slid away would bring back a removed Machine's options.
                onClose()
            },
            onDismiss = { confirmingRemoval = false },
        )
    }
}

/**
 * The tmux choice. The whole item toggles, so TalkBack reads the label and its supporting line
 * with the switch's state as one control. The supporting line matches SshTerminalSession: with the
 * option on, every connect and reconnect runs `tmux new -A -s mobile` instead of a login shell.
 */
@Composable
private fun TmuxItem(checked: Boolean, enabled: Boolean, onChange: (Boolean) -> Unit) {
    ListItem(
        supportingContent = { Text(stringResource(R.string.machine_options_tmux_supporting)) },
        trailingContent = {
            Switch(
                checked = checked,
                onCheckedChange = null,
                enabled = enabled,
                colors = tailtermSwitchColors(),
            )
        },
        colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
        modifier = Modifier
            .clip(MaterialTheme.shapes.large)
            .toggleable(value = checked, enabled = enabled, role = Role.Switch, onValueChange = onChange),
    ) { Text(stringResource(R.string.machine_options_tmux)) }
}

/** Asks before removing a manual Machine, naming what the phone forgets with it and the Sessions it closes. */
@Composable
internal fun RemoveMachineDialog(machine: Machine, openSessionCount: Int, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.remove_machine_title, machine.name)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.md)) {
                if (openSessionCount > 0) {
                    Text(pluralStringResource(R.plurals.remove_machine_sessions, openSessionCount, openSessionCount))
                }
                Text(stringResource(R.string.remove_machine_message))
            }
        },
        confirmButton = {
            TextButton(
                onClick = onConfirm,
                colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error),
            ) { Text(stringResource(R.string.remove_machine_confirm)) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.remove_machine_cancel)) } },
    )
}

/** Options in saved instance state: the Login user override, then the tmux choice. */
private val savedOptions = Saver<MachineOptions?, ArrayList<Any?>>(
    save = { options -> options?.let { arrayListOf(it.loginUserOverride, it.autoTmux) } },
    restore = { MachineOptions(loginUserOverride = it[0] as String?, autoTmux = it[1] as Boolean) },
)
