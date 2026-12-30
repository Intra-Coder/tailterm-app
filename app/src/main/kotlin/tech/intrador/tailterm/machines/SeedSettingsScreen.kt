package tech.intrador.tailterm.machines

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.clearText
import androidx.compose.foundation.text.input.rememberTextFieldState
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextFieldLabelPosition
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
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
import tech.intrador.tailterm.settings.ReorderHandle
import tech.intrador.tailterm.settings.SettingsScreen
import tech.intrador.tailterm.settings.moveActions
import tech.intrador.tailterm.settings.rememberReorderableListState
import tech.intrador.tailterm.settings.reorderableItem
import tech.intrador.tailterm.storage.AndroidSeedStore
import tech.intrador.tailterm.theme.spacing
import java.io.IOException
import java.util.Locale

private val magicDnsLabel = Regex("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")

/** Bundle-saveable row keys, kept distinct from the fixed rows in the same list. */
private const val SEED_KEY_PREFIX = "seed/"
private fun seedKey(name: String): String = SEED_KEY_PREFIX + name

private enum class SeedField { NAME, LOGIN }

@Composable
@OptIn(ExperimentalMaterial3Api::class)
internal fun SeedSettingsScreen(
    store: AndroidSeedStore,
    focusOnOpen: Boolean,
    onBack: () -> Unit,
    onSaved: suspend () -> Unit,
) {
    // [stored] is the list as loaded; [seeds] the owner's draft of it.
    var stored by rememberSaveable { mutableStateOf<ArrayList<String>?>(null) }
    var seeds by rememberSaveable { mutableStateOf<ArrayList<String>?>(null) }
    val nameInput = rememberTextFieldState()
    val input = nameInput.text.toString()
    var storedUser by rememberSaveable { mutableStateOf("") }
    var loginUser by rememberSaveable { mutableStateOf("") }
    var focusedOnOpen by rememberSaveable { mutableStateOf(false) }
    var loginError by rememberSaveable { mutableStateOf(false) }
    var nameRequired by rememberSaveable { mutableStateOf(false) }
    var focusError by remember { mutableStateOf<SeedField?>(null) }
    var saving by remember { mutableStateOf(false) }
    var storageError by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(store) {
        if (seeds == null) {
            try {
                val loaded = store.settings()
                stored = ArrayList(loaded.names)
                seeds = ArrayList(loaded.names)
                storedUser = loaded.loginUser.orEmpty()
                loginUser = storedUser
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

    val name = input.trim().lowercase(Locale.ROOT)
    val valid = current != null && magicDnsLabel.matches(name) && name !in current
    val nameFocus = remember { FocusRequester() }
    val loginFocus = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    val addIndex = if (current.isNullOrEmpty()) 1 else current.size + 1
    val focusEmpty = focusOnOpen && stored?.isEmpty() == true && !focusedOnOpen
    LaunchedEffect(focusEmpty) {
        if (focusEmpty && listState.layoutInfo.visibleItemsInfo.none { it.key == "add" }) {
            listState.scrollToItem(addIndex)
        }
    }

    LaunchedEffect(focusError) {
        val field = focusError ?: return@LaunchedEffect
        listState.scrollToItem(if (field == SeedField.NAME) addIndex else addIndex + 1)
        withFrameNanos { }
        val requester = if (field == SeedField.NAME) nameFocus else loginFocus
        if (requester.requestFocus()) {
            withFrameNanos { }
            keyboard?.show()
        }
        focusError = null
    }

    SettingsScreen(
        title = stringResource(R.string.seeds_settings),
        // A name typed but not yet added counts as an edit too: leaving would lose it.
        dirty = current != null && (current != stored || input.isNotBlank() || loginUser != storedUser),
        saving = saving,
        saveEnabled = current != null,
        onSave = {
            if (current != null) {
                val pending = name.takeIf { input.isNotBlank() }
                val next = if (pending == null) current else current + pending
                val user = loginUser.trim()
                val addsSeeds = next.any { it !in stored.orEmpty() }
                when {
                    pending != null && !valid -> focusError = SeedField.NAME
                    next.isEmpty() && user.isNotEmpty() && user != storedUser -> {
                        nameRequired = true
                        focusError = SeedField.NAME
                    }
                    next.isNotEmpty() && user.isEmpty() && (addsSeeds || storedUser.isNotEmpty()) -> {
                        loginError = true
                        focusError = SeedField.LOGIN
                    }
                    else -> {
                        saving = true
                        storageError = false
                        scope.launch {
                            try {
                                store.save(next, user)
                                onSaved()
                            } catch (_: IOException) {
                                storageError = true
                            } finally {
                                saving = false
                            }
                        }
                    }
                }
            }
        },
        onLeave = onBack,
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
                    stringResource(R.string.seeds_explanation),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm),
                )
            }
            if (current != null) {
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
                    val add = {
                        if (valid) {
                            seeds = ArrayList(current + name)
                            nameInput.clearText()
                            nameRequired = false
                        }
                    }
                    LaunchedEffect(focusEmpty) {
                        if (focusEmpty) {
                            focusedOnOpen = true
                            nameFocus.requestFocus()
                            keyboard?.show()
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
                            state = nameInput,
                            labelPosition = TextFieldLabelPosition.Cutout(isAlwaysMinimized = true),
                            label = { Text(stringResource(R.string.seeds_name)) },
                            placeholder = { Text(stringResource(R.string.seeds_name_example)) },
                            supportingText = {
                                Text(stringResource(when {
                                    nameRequired && input.isBlank() -> R.string.seeds_name_required
                                    name in current -> R.string.seeds_name_duplicate
                                    !valid && input.isNotBlank() -> R.string.seeds_name_invalid
                                    else -> R.string.seeds_name_supporting
                                }))
                            },
                            lineLimits = TextFieldLineLimits.SingleLine,
                            enabled = !saving,
                            isError = (!valid && input.isNotBlank()) || (nameRequired && input.isBlank()),
                            keyboardOptions = KeyboardOptions(
                                capitalization = KeyboardCapitalization.None,
                                autoCorrectEnabled = false,
                                keyboardType = KeyboardType.Uri,
                                imeAction = ImeAction.Done,
                            ),
                            onKeyboardAction = { add() },
                            modifier = Modifier.fillMaxWidth().focusRequester(nameFocus),
                        )
                        TextButton(enabled = !saving && valid, onClick = add) { Text(stringResource(R.string.seeds_add)) }
                    }
                }
                item(key = "login") {
                    OutlinedTextField(
                        value = loginUser,
                        onValueChange = {
                            loginUser = it
                            loginError = false
                        },
                        label = { Text(stringResource(R.string.seeds_login)) },
                        supportingText = {
                            Text(stringResource(if (loginError) R.string.seeds_login_required else R.string.seeds_login_supporting))
                        },
                        isError = loginError,
                        singleLine = true,
                        enabled = !saving,
                        keyboardOptions = KeyboardOptions(
                            capitalization = KeyboardCapitalization.None,
                            autoCorrectEnabled = false,
                        ),
                        modifier = Modifier.fillMaxWidth()
                            .padding(horizontal = MaterialTheme.spacing.lg)
                            .focusRequester(loginFocus),
                    )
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
