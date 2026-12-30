package tech.intrador.tailterm.machines

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch
import tech.intrador.tailterm.R
import tech.intrador.tailterm.SeedStore
import tech.intrador.tailterm.settings.ReorderHandle
import tech.intrador.tailterm.settings.SettingsScreen
import tech.intrador.tailterm.settings.moveActions
import tech.intrador.tailterm.settings.rememberReorderableListState
import tech.intrador.tailterm.settings.reorderableItem
import tech.intrador.tailterm.theme.spacing
import java.io.IOException
import java.util.Locale

private val magicDnsLabel = Regex("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")

/** Bundle-saveable row keys, kept distinct from the fixed rows in the same list. */
private const val SEED_KEY_PREFIX = "seed/"
private fun seedKey(name: String): String = SEED_KEY_PREFIX + name

@Composable
internal fun SeedSettingsScreen(store: SeedStore, onBack: () -> Unit, onSaved: () -> Unit) {
    // [stored] is the list as loaded; [seeds] the owner's draft of it.
    var stored by rememberSaveable { mutableStateOf<ArrayList<String>?>(null) }
    var seeds by rememberSaveable { mutableStateOf<ArrayList<String>?>(null) }
    var input by rememberSaveable { mutableStateOf("") }
    var saving by remember { mutableStateOf(false) }
    var storageError by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(store) {
        if (seeds == null) {
            try {
                val loaded = ArrayList(store.load())
                stored = loaded
                seeds = ArrayList(loaded)
            } catch (_: IOException) {
                storageError = true
            }
        }
    }

    fun move(from: Int, to: Int) {
        val current = seeds ?: return
        if (from !in current.indices || to !in current.indices) return
        seeds = ArrayList(current).apply { add(to, removeAt(from)) }
    }

    val current = seeds
    val listState = rememberLazyListState()
    val reorder = rememberReorderableListState(
        listState,
        isReorderable = { it is String && it.startsWith(SEED_KEY_PREFIX) },
    ) { from, to ->
        val list = seeds ?: return@rememberReorderableListState
        move(
            list.indexOf((from as String).removePrefix(SEED_KEY_PREFIX)),
            list.indexOf((to as String).removePrefix(SEED_KEY_PREFIX)),
        )
    }

    SettingsScreen(
        title = stringResource(R.string.seeds_settings),
        // A name typed but not yet added counts as an edit too: leaving would lose it.
        dirty = current != null && (current != stored || input.isNotBlank()),
        saving = saving,
        saveEnabled = current != null,
        onSave = {
            if (current != null) {
                saving = true
                storageError = false
                scope.launch {
                    try {
                        store.save(current)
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
    ) { padding ->
        LazyColumn(
            state = listState,
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(
                top = padding.calculateTopPadding() + MaterialTheme.spacing.sm,
                bottom = padding.calculateBottomPadding() + MaterialTheme.spacing.xl,
            ),
            verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.xs),
        ) {
            item(key = "explanation") {
                Text(
                    stringResource(R.string.seeds_explanation),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm),
                )
            }
            if (current != null) {
                if (current.isEmpty()) {
                    item(key = "empty") {
                        Text(
                            stringResource(R.string.seeds_empty),
                            modifier = Modifier.padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm),
                        )
                    }
                }
                itemsIndexed(current, key = { _, seed -> seedKey(seed) }) { index, seed ->
                    val key = seedKey(seed)
                    val dragging = reorder.draggingKey == key
                    SeedRow(
                        position = index + 1,
                        seed = seed,
                        dragging = dragging,
                        enabled = !saving,
                        handle = { ReorderHandle(reorder, key, enabled = !saving) },
                        actions = moveActions(
                            onMoveUp = if (!saving && index > 0) ({ move(index, index - 1) }) else null,
                            onMoveDown = if (!saving && index < current.lastIndex) ({ move(index, index + 1) }) else null,
                        ),
                        onRemove = { seeds = ArrayList(current).apply { removeAt(index) } },
                        modifier = Modifier
                            .reorderableItem(reorder, key)
                            .then(if (dragging) Modifier else Modifier.animateItem()),
                    )
                }
                item(key = "add") {
                    val name = input.trim().lowercase(Locale.ROOT)
                    val valid = magicDnsLabel.matches(name) && name !in current
                    val add = {
                        if (valid) {
                            seeds = ArrayList(current + name)
                            input = ""
                        }
                    }
                    Column(
                        modifier = Modifier.padding(
                            start = MaterialTheme.spacing.lg,
                            end = MaterialTheme.spacing.lg,
                            top = MaterialTheme.spacing.md,
                        ),
                    ) {
                        OutlinedTextField(
                            value = input,
                            onValueChange = { input = it },
                            label = { Text(stringResource(R.string.seeds_name)) },
                            supportingText = { Text(stringResource(R.string.seeds_name_supporting)) },
                            singleLine = true,
                            enabled = !saving,
                            isError = input.isNotBlank() && !valid,
                            keyboardOptions = KeyboardOptions(
                                capitalization = KeyboardCapitalization.None,
                                autoCorrectEnabled = false,
                                keyboardType = KeyboardType.Uri,
                                imeAction = ImeAction.Done,
                            ),
                            keyboardActions = KeyboardActions(onDone = { add() }),
                            modifier = Modifier.fillMaxWidth(),
                        )
                        TextButton(enabled = !saving && valid, onClick = add) { Text(stringResource(R.string.seeds_add)) }
                    }
                }
            }
            if (storageError) {
                item(key = "error") {
                    Text(
                        stringResource(R.string.seeds_storage_error),
                        color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm),
                    )
                }
            }
        }
    }
}

/**
 * One Seed: drag handle, position and name, and a remove icon. The handle and the label read as
 * one TalkBack node carrying the move actions; the remove button stays its own control.
 */
@Composable
private fun SeedRow(
    position: Int,
    seed: String,
    dragging: Boolean,
    enabled: Boolean,
    handle: @Composable () -> Unit,
    actions: List<CustomAccessibilityAction>,
    onRemove: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        modifier = modifier.fillMaxWidth(),
        color = if (dragging) MaterialTheme.colorScheme.surfaceContainerHigh else MaterialTheme.colorScheme.surface,
        shadowElevation = if (dragging) 6.dp else 0.dp,
    ) {
        Row(
            modifier = Modifier.heightIn(min = 56.dp).padding(horizontal = MaterialTheme.spacing.xs),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                modifier = Modifier
                    .weight(1f)
                    .semantics(mergeDescendants = true) { customActions = actions },
                verticalAlignment = Alignment.CenterVertically,
            ) {
                handle()
                Text(
                    stringResource(R.string.seeds_position, position, seed),
                    style = MaterialTheme.typography.bodyLarge,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            IconButton(onClick = onRemove, enabled = enabled) {
                Icon(
                    painterResource(R.drawable.settings_symbol_delete),
                    contentDescription = stringResource(R.string.seeds_remove_action, seed),
                )
            }
        }
    }
}
