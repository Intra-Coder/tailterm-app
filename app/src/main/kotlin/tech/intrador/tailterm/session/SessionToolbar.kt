package tech.intrador.tailterm.session

import androidx.annotation.DrawableRes
import androidx.annotation.StringRes
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.SecondaryScrollableTabRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.MutableFloatState
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.R
import tech.intrador.tailterm.TerminalFontSize
import tech.intrador.tailterm.theme.spacing

@Composable
internal fun SessionToolbar(
    tabs: List<SessionRegistry.Tab>,
    current: SessionRegistry.Tab,
    active: ActiveSession?,
    onSelect: (SessionRegistry.Tab) -> Unit,
    onCopyScreen: () -> Unit,
    onPaste: () -> Unit,
    onMachines: () -> Unit,
    onDisconnect: () -> Unit,
    onReconnect: () -> Unit,
    onClose: () -> Unit,
    onFiles: (Machine) -> Unit,
    onExtraKeys: () -> Unit,
) {
    val machine = active?.machine ?: current.machine
    Surface(
        color = SessionScheme.barBackground,
        contentColor = SessionScheme.barForeground,
        modifier = Modifier.fillMaxWidth(),
    ) {
        // One row in both forms, at the same height: opening a second Session doesn't resize the terminal.
        Row(verticalAlignment = Alignment.CenterVertically) {
            SessionBarButton(R.drawable.session_symbol_arrow_back, R.string.session_show_machines, onMachines)
            if (tabs.size > 1) {
                SessionTabRow(tabs, current, onSelect, Modifier.weight(1f))
            } else {
                SessionTitle(machine, active?.phase.displayStatus, Modifier.weight(1f))
            }
            key(current.id) {
                SessionMenu(
                    active = active,
                    onCopyScreen = onCopyScreen,
                    onPaste = onPaste,
                    onFiles = { onFiles(machine) },
                    onExtraKeys = onExtraKeys,
                    onDisconnect = onDisconnect,
                    onReconnect = onReconnect,
                    onClose = onClose,
                )
            }
        }
    }
}

/**
 * The only open Session: its Machine's name. The terminal area below shows a wait or an end on
 * screen, so the state here is only spoken.
 */
@Composable
private fun SessionTitle(machine: Machine, status: SessionStatus, modifier: Modifier = Modifier) {
    val stateLabel = stringResource(status.labelRes)
    Text(
        machine.name,
        modifier = modifier
            .padding(horizontal = MaterialTheme.spacing.sm)
            .semantics {
                heading()
                stateDescription = stateLabel
            },
        style = MaterialTheme.typography.titleMedium,
        maxLines = 1,
        overflow = TextOverflow.Ellipsis,
    )
}

@Composable
private fun SessionTabRow(
    tabs: List<SessionRegistry.Tab>,
    current: SessionRegistry.Tab,
    onSelect: (SessionRegistry.Tab) -> Unit,
    modifier: Modifier = Modifier,
) {
    val selectedIndex = tabs.indexOf(current)
    val duplicateNames = tabs.groupingBy { it.machine.name }.eachCount()
    val spacing = MaterialTheme.spacing
    SecondaryScrollableTabRow(
        selectedTabIndex = selectedIndex,
        modifier = modifier,
        containerColor = SessionScheme.barBackground,
        contentColor = SessionScheme.barForeground,
        edgePadding = 0.dp,
        minTabWidth = 48.dp,
        // The selected pill draws its own edge.
        indicator = {},
        divider = {},
    ) {
        tabs.forEach { tab ->
            key(tab.id) {
                val active by tab.session.active.collectAsState()
                val name = tab.machine.name
                val label = if (duplicateNames.getValue(name) > 1) {
                    stringResource(R.string.session_tab_label, name, tab.id)
                } else {
                    name
                }
                val status = active?.phase.displayStatus
                val stateLabel = stringResource(status.labelRes)
                Tab(
                    selected = tab == current,
                    onClick = { onSelect(tab) },
                    modifier = Modifier.widthIn(min = 48.dp, max = 200.dp)
                        .heightIn(min = 48.dp)
                        .semantics { stateDescription = stateLabel },
                    selectedContentColor = SessionScheme.barForeground,
                    unselectedContentColor = SessionScheme.barMuted,
                ) {
                    val selected = tab == current
                    Row(
                        // 36 dp of pill inside the tab's 48 dp touch target.
                        Modifier.padding(horizontal = spacing.xs)
                            .heightIn(min = 36.dp)
                            .then(
                                if (selected) {
                                    Modifier.background(SessionScheme.surfaceContainerHigh, CircleShape)
                                        .border(1.dp, SessionScheme.accent, CircleShape)
                                } else {
                                    Modifier
                                },
                            )
                            .padding(horizontal = spacing.md),
                        horizontalArrangement = Arrangement.spacedBy(spacing.sm),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(
                            painterResource(status.iconRes),
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                            tint = status.iconTint,
                        )
                        Text(label, style = MaterialTheme.typography.labelLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
    }
}

@Composable
private fun SessionBarButton(@DrawableRes icon: Int, @StringRes label: Int, onClick: () -> Unit) {
    IconButton(
        onClick = onClick,
        modifier = Modifier.size(48.dp),
        colors = IconButtonDefaults.iconButtonColors(contentColor = SessionScheme.barForeground),
    ) {
        Icon(painterResource(icon), contentDescription = stringResource(label))
    }
}

@Composable
private fun SessionMenu(
    active: ActiveSession?,
    onCopyScreen: () -> Unit,
    onPaste: () -> Unit,
    onFiles: () -> Unit,
    onExtraKeys: () -> Unit,
    onDisconnect: () -> Unit,
    onReconnect: () -> Unit,
    onClose: () -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    val phase = active?.phase
    val ended = phase is SessionPhase.Ended
    Box {
        SessionBarButton(R.drawable.session_symbol_more_vert, R.string.session_actions) { expanded = true }
        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false },
            containerColor = SessionScheme.surfaceContainerHigh,
            tonalElevation = 0.dp,
            border = BorderStroke(1.dp, SessionScheme.outline),
        ) {
            if (active != null) FontSizeRow(active.fontSize)
            // Covered by the wait while the Session connects.
            SessionMenuItem(
                label = R.string.session_copy_screen,
                icon = R.drawable.session_symbol_content_copy,
                enabled = phase is SessionPhase.Connected || ended,
            ) {
                expanded = false
                onCopyScreen()
            }
            SessionMenuItem(R.string.extra_key_paste, R.drawable.session_symbol_content_paste, enabled = phase is SessionPhase.Connected) {
                expanded = false
                onPaste()
            }
            HorizontalDivider(
                modifier = Modifier.padding(vertical = MaterialTheme.spacing.xs),
                color = SessionScheme.barMuted,
            )
            SessionMenuItem(R.string.files_open, R.drawable.session_symbol_folder) {
                expanded = false
                onFiles()
            }
            HorizontalDivider(
                modifier = Modifier.padding(vertical = MaterialTheme.spacing.xs),
                color = SessionScheme.barMuted,
            )
            SessionMenuItem(
                label = R.string.session_disconnect,
                icon = R.drawable.session_symbol_link_off,
                enabled = phase != null && !ended,
            ) {
                expanded = false
                onDisconnect()
            }
            Spacer(Modifier.height(MaterialTheme.spacing.sm))
            SessionMenuItem(R.string.session_close_tab, R.drawable.session_symbol_close) {
                expanded = false
                onClose()
            }
            if (ended) {
                Spacer(Modifier.height(MaterialTheme.spacing.sm))
                SessionMenuItem(R.string.session_reconnect, R.drawable.session_symbol_refresh) {
                    expanded = false
                    onReconnect()
                }
            }
            // A settings entry, kept apart from the Session's own actions above.
            HorizontalDivider(
                modifier = Modifier.padding(vertical = MaterialTheme.spacing.xs),
                color = SessionScheme.barMuted,
            )
            SessionMenuItem(R.string.extra_keys_settings, R.drawable.session_symbol_keyboard) {
                expanded = false
                onExtraKeys()
            }
        }
    }
}

/** A− and A+ on the size that pinching the terminal also sets; the menu stays open between steps. */
@Composable
private fun FontSizeRow(fontSize: MutableFloatState) {
    val size = fontSize.floatValue
    val sizeLabel = stringResource(R.string.session_font_size_value, size.roundToInt())
    Row(
        Modifier.padding(start = MaterialTheme.spacing.md),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            stringResource(R.string.session_font_size),
            modifier = Modifier.weight(1f).semantics {
                liveRegion = LiveRegionMode.Polite
                stateDescription = sizeLabel
            },
            color = SessionScheme.barForeground,
            style = MaterialTheme.typography.labelLarge,
        )
        FontSizeButton(R.string.session_font_smaller, R.string.session_font_smaller_label, TerminalFontSize.smaller(size), fontSize)
        FontSizeButton(R.string.session_font_larger, R.string.session_font_larger_label, TerminalFontSize.larger(size), fontSize)
    }
}

/** One step to [target]; disabled at the limit, where the step would change nothing. */
@Composable
private fun FontSizeButton(@StringRes text: Int, @StringRes label: Int, target: Float, fontSize: MutableFloatState) {
    val description = stringResource(label)
    TextButton(
        onClick = { fontSize.floatValue = target },
        enabled = target != fontSize.floatValue,
        modifier = Modifier.sizeIn(minWidth = 48.dp, minHeight = 48.dp),
        colors = ButtonDefaults.textButtonColors(
            contentColor = SessionScheme.barForeground,
            disabledContentColor = SessionScheme.barMuted,
        ),
    ) {
        Text(stringResource(text), Modifier.clearAndSetSemantics { contentDescription = description })
    }
}

@Composable
private fun SessionMenuItem(@StringRes label: Int, @DrawableRes icon: Int, enabled: Boolean = true, onClick: () -> Unit) {
    DropdownMenuItem(
        text = { Text(stringResource(label)) },
        leadingIcon = { Icon(painterResource(icon), contentDescription = null) },
        onClick = onClick,
        enabled = enabled,
        modifier = Modifier.heightIn(min = 48.dp),
        colors = MenuDefaults.itemColors(
            textColor = SessionScheme.barForeground,
            leadingIconColor = SessionScheme.barForeground,
            disabledTextColor = SessionScheme.barMuted,
            disabledLeadingIconColor = SessionScheme.barMuted,
        ),
    )
}

/** The three states used wherever the UI lists open Sessions. */
internal enum class SessionStatus(@StringRes val labelRes: Int, @DrawableRes val iconRes: Int, val iconTint: Color) {
    Connecting(R.string.session_status_connecting, R.drawable.session_symbol_hourglass_empty, SessionScheme.stateConnecting),
    Connected(R.string.session_status_connected, R.drawable.session_symbol_check_circle, SessionScheme.stateConnected),
    Ended(R.string.session_status_ended, R.drawable.session_symbol_stop, SessionScheme.stateEnded),
}

internal val SessionPhase?.displayStatus: SessionStatus
    get() = when (this) {
        null, SessionPhase.Connecting, is SessionPhase.ConfirmHostKey, is SessionPhase.AwaitingApproval -> SessionStatus.Connecting
        SessionPhase.Connected -> SessionStatus.Connected
        is SessionPhase.Ended -> SessionStatus.Ended
    }
