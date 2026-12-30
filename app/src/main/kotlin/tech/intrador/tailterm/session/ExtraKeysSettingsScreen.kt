package tech.intrador.tailterm.session

import androidx.annotation.StringRes
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import java.io.IOException
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import tech.intrador.tailterm.ExtraKey
import tech.intrador.tailterm.ExtraKeyChoice
import tech.intrador.tailterm.ExtraKeysLayout
import tech.intrador.tailterm.ExtraKeysStore
import tech.intrador.tailterm.R
import tech.intrador.tailterm.settings.ReorderHandle
import tech.intrador.tailterm.settings.SettingsScreen
import tech.intrador.tailterm.settings.moveActions
import tech.intrador.tailterm.settings.rememberReorderableListState
import tech.intrador.tailterm.settings.reorderableItem
import tech.intrador.tailterm.theme.spacing
import tech.intrador.tailterm.theme.tailtermSwitchColors

/**
 * "Teclas extras": the owner shows or hides each extra key and drags them into order. The
 * draft applies to every Session once saved, through [store]; "Restaurar padrão" in the overflow
 * menu resets the draft to the default row, still to be saved. The last shown key's switch is
 * disabled, so the row under the terminal never ends up empty.
 */
@Composable
internal fun ExtraKeysSettingsScreen(store: ExtraKeysStore, onBack: () -> Unit, onSaved: () -> Unit) {
    // [stored] is the layout as loaded; [draft] the owner's edit of it, both in their stored form
    // so they survive a configuration change.
    var stored by rememberSaveable { mutableStateOf<String?>(null) }
    var draftCode by rememberSaveable { mutableStateOf<String?>(null) }
    var saving by remember { mutableStateOf(false) }
    var storageError by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(store) {
        if (draftCode == null) {
            val loaded = store.layout.first().encode()
            stored = loaded
            draftCode = loaded
        }
    }
    val draft = draftCode?.let(ExtraKeysLayout::decode)
    fun edit(change: (ExtraKeysLayout) -> ExtraKeysLayout) {
        val current = draftCode?.let(ExtraKeysLayout::decode) ?: return
        draftCode = change(current).encode()
    }

    val listState = rememberLazyListState()
    val reorder = rememberReorderableListState(listState, isReorderable = { it is ExtraKey }) { from, to ->
        edit { layout -> layout.moved(from as ExtraKey, layout.keys.indexOfFirst { it.key == to }) }
    }

    SettingsScreen(
        title = stringResource(R.string.extra_keys_settings),
        dirty = draftCode != null && draftCode != stored,
        saving = saving,
        saveEnabled = draft != null,
        onSave = {
            if (draft != null) {
                saving = true
                storageError = false
                scope.launch {
                    try {
                        store.save(draft)
                        onSaved()
                    } catch (_: IOException) {
                        storageError = true
                    } finally {
                        saving = false
                    }
                }
            }
        },
        onLeave = onBack,
        actions = {
            OverflowMenu(
                restoreEnabled = draft != null && !draft.isDefault && !saving,
                onRestore = { edit { it.restored() } },
            )
        },
    ) { padding ->
        val layoutDirection = LocalLayoutDirection.current
        LazyColumn(
            state = listState,
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(
                start = padding.calculateStartPadding(layoutDirection),
                end = padding.calculateEndPadding(layoutDirection),
                top = padding.calculateTopPadding() + MaterialTheme.spacing.sm,
                bottom = padding.calculateBottomPadding() + MaterialTheme.spacing.xl,
            ),
            verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.xs),
        ) {
            item(key = "explanation") {
                Text(
                    stringResource(R.string.extra_keys_explanation),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm),
                )
            }
            if (draft != null) {
                itemsIndexed(draft.keys, key = { _, choice -> choice.key }) { index, choice ->
                    val key = choice.key
                    val dragging = reorder.draggingKey == key
                    ExtraKeyRow(
                        choice = choice,
                        // A shown key that is the last one shown can't be switched off.
                        locked = choice.shown && !draft.canHide(key),
                        dragging = dragging,
                        enabled = !saving,
                        handle = { ReorderHandle(reorder, key, enabled = !saving) },
                        actions = moveActions(
                            onMoveUp = if (!saving && index > 0) ({ edit { it.moved(key, index - 1) } }) else null,
                            onMoveDown = if (!saving && index < draft.keys.lastIndex) ({ edit { it.moved(key, index + 1) } }) else null,
                        ),
                        onToggle = { edit { it.toggled(key) } },
                        modifier = Modifier
                            .reorderableItem(reorder, key)
                            .then(if (dragging) Modifier else Modifier.animateItem()),
                    )
                }
            }
            if (storageError) {
                item(key = "error") {
                    Text(
                        stringResource(R.string.extra_keys_storage_error),
                        color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm),
                    )
                }
            }
        }
    }
}

@Composable
private fun OverflowMenu(restoreEnabled: Boolean, onRestore: () -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        IconButton(onClick = { expanded = true }) {
            Icon(
                painterResource(R.drawable.session_symbol_more_vert),
                contentDescription = stringResource(R.string.extra_keys_more),
            )
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            DropdownMenuItem(
                text = { Text(stringResource(R.string.extra_keys_restore_default)) },
                enabled = restoreEnabled,
                onClick = {
                    expanded = false
                    onRestore()
                },
            )
        }
    }
}

/**
 * One choice: drag handle, a preview of its keycap, its name, and a switch. The handle, preview,
 * name and switch read as one TalkBack switch carrying the move actions; the whole row toggles.
 */
@Composable
private fun ExtraKeyRow(
    choice: ExtraKeyChoice,
    locked: Boolean,
    dragging: Boolean,
    enabled: Boolean,
    handle: @Composable () -> Unit,
    actions: List<CustomAccessibilityAction>,
    onToggle: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val canToggle = enabled && !locked
    Surface(
        modifier = modifier.fillMaxWidth(),
        color = if (dragging) MaterialTheme.colorScheme.surfaceContainerHigh else MaterialTheme.colorScheme.surface,
        shadowElevation = if (dragging) 6.dp else 0.dp,
    ) {
        Row(
            modifier = Modifier
                .heightIn(min = 56.dp)
                .toggleable(value = choice.shown, enabled = canToggle, role = Role.Switch, onValueChange = { onToggle() })
                .semantics { customActions = actions }
                .padding(start = MaterialTheme.spacing.xs, end = MaterialTheme.spacing.lg),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.md),
        ) {
            handle()
            KeyPreview(choice.key, shown = choice.shown)
            Column(Modifier.weight(1f)) {
                Text(stringResource(choice.key.nameRes), style = MaterialTheme.typography.bodyLarge)
                if (locked) {
                    Text(
                        stringResource(R.string.extra_keys_last_shown),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            Switch(checked = choice.shown, onCheckedChange = null, enabled = canToggle, colors = tailtermSwitchColors())
        }
    }
}

/**
 * The key as the row under the terminal draws it, in the Session's colours, so the list reads as
 * the row itself. It is decoration for TalkBack, which reads the key's name instead.
 */
@Composable
private fun KeyPreview(key: ExtraKey, shown: Boolean) {
    Box(
        Modifier
            .widthIn(min = 40.dp)
            .height(32.dp)
            .clip(ExtraKeyShape)
            .background(if (shown) SessionScheme.surfaceContainerHigh else MaterialTheme.colorScheme.surfaceContainerHighest)
            .border(1.dp, if (shown) SessionScheme.outline else MaterialTheme.colorScheme.outlineVariant, ExtraKeyShape)
            .padding(horizontal = MaterialTheme.spacing.sm)
            .clearAndSetSemantics {},
        contentAlignment = Alignment.Center,
    ) {
        Text(
            stringResource(key.capRes),
            style = MaterialTheme.typography.labelLarge,
            color = if (shown) SessionScheme.keyForeground else MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
        )
    }
}

/** What the keycap shows; the arrows show all four of theirs. */
@get:StringRes
private val ExtraKey.capRes: Int
    get() = when (this) {
        ExtraKey.Escape -> R.string.extra_key_escape
        ExtraKey.Ctrl -> R.string.extra_key_ctrl
        ExtraKey.Alt -> R.string.extra_key_alt
        ExtraKey.Tab -> R.string.extra_key_tab
        ExtraKey.Arrows -> R.string.extra_keys_cap_arrows
        ExtraKey.Pipe -> R.string.extra_key_pipe
        ExtraKey.Tilde -> R.string.extra_key_tilde
        ExtraKey.Slash -> R.string.extra_key_slash
        ExtraKey.Dash -> R.string.session_key_dash
        ExtraKey.Home -> R.string.session_key_home
        ExtraKey.End -> R.string.session_key_end
        ExtraKey.PageUp -> R.string.session_key_page_up
        ExtraKey.PageDown -> R.string.session_key_page_down
        ExtraKey.Paste -> R.string.extra_key_paste
    }

/** The name the list and TalkBack read; glyph keys use the spoken names of the row's keys. */
@get:StringRes
private val ExtraKey.nameRes: Int
    get() = when (this) {
        ExtraKey.Escape -> R.string.extra_keys_name_escape
        ExtraKey.Ctrl -> R.string.extra_keys_name_ctrl
        ExtraKey.Alt -> R.string.extra_keys_name_alt
        ExtraKey.Tab -> R.string.extra_keys_name_tab
        ExtraKey.Arrows -> R.string.extra_keys_name_arrows
        ExtraKey.Pipe -> R.string.extra_key_pipe_label
        ExtraKey.Tilde -> R.string.extra_key_tilde_label
        ExtraKey.Slash -> R.string.extra_key_slash_label
        ExtraKey.Dash -> R.string.session_key_dash_label
        ExtraKey.Home -> R.string.session_key_home_label
        ExtraKey.End -> R.string.session_key_end_label
        ExtraKey.PageUp -> R.string.session_key_page_up_label
        ExtraKey.PageDown -> R.string.session_key_page_down_label
        ExtraKey.Paste -> R.string.extra_keys_name_paste
    }
