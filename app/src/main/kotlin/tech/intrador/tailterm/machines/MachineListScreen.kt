package tech.intrador.tailterm.machines

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.TopAppBarScrollBehavior
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import tech.intrador.tailterm.Discovery
import tech.intrador.tailterm.ListSource
import tech.intrador.tailterm.EmptyState
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.MachineDirectory
import tech.intrador.tailterm.MachineOs
import tech.intrador.tailterm.MachineStatus
import tech.intrador.tailterm.R
import tech.intrador.tailterm.VpnOffNotice
import tech.intrador.tailterm.rowAddress
import tech.intrador.tailterm.session.SessionRegistry
import tech.intrador.tailterm.session.TerminalFont
import tech.intrador.tailterm.status
import tech.intrador.tailterm.theme.spacing
import tech.intrador.tailterm.theme.tailtermColors

/**
 * The owner's Machines: online ones first, offline ones in a collapsed section. Tapping a
 * Machine calls [onOpen], which resumes its most recently used Session when it has one; "Nova
 * sessão" in the card's menu calls [onNewSession] for another one. Manual Machines are marked
 * and offer removal, which the owner confirms before [onRemove].
 *
 * The top app bar carries the settings action to the Seed list ([onSettings]) and, while there are
 * open Sessions, a chip with their count that calls [onOpenSessions]. [openSessions] are the tabs
 * the Session registry holds — live and ended ones alike, since an ended tab stays open until it
 * is closed — and also mark their Machines' cards. The state's source names the Seed and the time
 * of the last list a Seed answered with, in one line under the bar, from the same snapshot as the
 * cards. Adicionar floats at the bottom and calls [onAdd].
 *
 * "Recentes" above the full list holds the [RecentShown] Machines most recently opened in a
 * Session, from the same snapshot ([tech.intrador.tailterm.MachineList.recent]). With more than
 * [SearchThreshold] Machines the top bar offers a search that turns the bar into a name field
 * and the list into the Machines matching it, ignoring case and accents
 * ([tech.intrador.tailterm.MachineList.matching]); Back or the bar's arrow closes it.
 */
@Composable
@OptIn(ExperimentalMaterial3Api::class)
fun MachineListScreen(
    state: MachineListState,
    onOpen: (Machine) -> Unit,
    onRetry: () -> Unit,
    onOptions: (Machine) -> Unit,
    modifier: Modifier = Modifier,
    openSessions: List<SessionRegistry.Tab> = emptyList(),
    onOpenSessions: () -> Unit = {},
    // No default: "Nova sessão" must open one more even when a tap would have resumed, so a
    // caller that resumes in [onOpen] cannot satisfy both with one function.
    onNewSession: (Machine) -> Unit,
    onAdd: () -> Unit,
    onSettings: () -> Unit = {},
    onConfigure: () -> Unit = onSettings,
    restoreConfigureFocus: Boolean = false,
    onConfigureFocusRestored: () -> Unit = {},
    onRemove: (Machine) -> Unit = {},
    onFiles: (Machine) -> Unit = {},
    onRemote: (Machine) -> Unit = {},
) {
    var offlineExpanded by rememberSaveable { mutableStateOf(false) }
    var removing by rememberSaveable { mutableStateOf<String?>(null) }
    var searchOpen by rememberSaveable { mutableStateOf(false) }
    var query by rememberSaveable { mutableStateOf("") }
    val searchable = state.machines.size > SearchThreshold
    fun closeSearch() {
        searchOpen = false
        query = ""
    }
    // A list that shrinks to a short one (a refresh, a removal) takes the search away with it.
    LaunchedEffect(searchable) { if (!searchable) closeSearch() }
    BackHandler(enabled = searchOpen) { closeSearch() }
    val topBarScroll = TopAppBarDefaults.pinnedScrollBehavior()
    val openCounts = openSessions.groupingBy { it.machine.name }.eachCount()
    val assets = LocalContext.current.assets
    val accessFont = remember(assets) { FontFamily(TerminalFont.load(assets)) }
    val row: @Composable (Machine) -> Unit = { machine ->
        MachineCard(
            machine,
            accessFont,
            onOpen,
            onOptions,
            onFiles,
            onRemote,
            openSessionCount = openCounts[machine.name] ?: 0,
            onNewSession = onNewSession,
            onRemove = { removing = it.name },
        )
    }
    Scaffold(
        modifier = modifier.nestedScroll(topBarScroll.nestedScrollConnection),
        topBar = {
            if (searchOpen) {
                SearchTopBar(query, onQuery = { query = it }, onClose = ::closeSearch, scrollBehavior = topBarScroll)
            } else TopAppBar(
                title = { Text(stringResource(R.string.app_name), maxLines = 1, overflow = TextOverflow.Ellipsis) },
                actions = {
                    if (openSessions.isNotEmpty()) SessionsChip(openSessions.size, onOpenSessions)
                    if (searchable) {
                        IconButton(onClick = { searchOpen = true }) {
                            Icon(
                                painterResource(R.drawable.machine_list_symbol_search),
                                contentDescription = stringResource(R.string.machines_search_action),
                            )
                        }
                    }
                    IconButton(onClick = onSettings) {
                        Icon(
                            painterResource(R.drawable.machine_list_symbol_settings),
                            contentDescription = stringResource(R.string.machines_seeds_action),
                        )
                    }
                },
                scrollBehavior = topBarScroll,
            )
        },
        floatingActionButton = {
            val addLabel = stringResource(R.string.machines_add_action)
            ExtendedFloatingActionButton(
                onClick = onAdd,
                containerColor = MaterialTheme.colorScheme.primary,
                contentColor = MaterialTheme.colorScheme.onPrimary,
                // The extended button drops its text from the semantics tree, so TalkBack gets
                // the action's name here; it starts with the visible "Adicionar".
                modifier = Modifier.semantics { contentDescription = addLabel },
                icon = { Icon(painterResource(R.drawable.machine_list_symbol_add), contentDescription = null) },
                text = { Text(stringResource(R.string.machines_add)) },
            )
        },
    ) { contentPadding ->
        PullToRefreshBox(
            isRefreshing = state is MachineListState.Discovering,
            onRefresh = onRetry,
            modifier = Modifier.fillMaxSize().padding(top = contentPadding.calculateTopPadding()),
        ) {
            BoxWithConstraints(Modifier.fillMaxSize()) {
                // In a short window the notice scrolls with the list, including its button.
                val roomForCenteredNotice = maxHeight >= FabHeight +
                    contentPadding.calculateBottomPadding() + (130 * LocalDensity.current.fontScale).dp
                MachineList(
                    state,
                    state.list.source,
                    row,
                    recentCard = { machine -> RecentCard(machine, openCounts[machine.name] ?: 0, onOpen) },
                    onRetry,
                    onConfigure,
                    restoreConfigureFocus,
                    onConfigureFocusRestored,
                    roomForCenteredNotice,
                    contentPadding,
                    offlineExpanded,
                    onToggleOffline = { offlineExpanded = !offlineExpanded },
                    query = query.takeIf { searchOpen }.orEmpty(),
                )
            }
        }
    }
    state.machines.firstOrNull { it.manual && it.name == removing }?.let { machine ->
        RemoveMachineDialog(
            machine = machine,
            openSessionCount = openCounts[machine.name] ?: 0,
            onConfirm = {
                removing = null
                onRemove(machine)
            },
            onDismiss = { removing = null },
        )
    }
}

/** Machines on the list before its top bar offers a search. */
private const val SearchThreshold = 8

/** Recent Machines the "Recentes" section shows; the launcher offers up to [MachineDirectory.RECENT_LIMIT]. */
private const val RecentShown = 3

/**
 * The top bar while searching: the arrow closes the search, the field filters as the owner
 * types, and the clear action empties it. The field takes focus on opening so the keyboard is
 * up at once, and asks for no autocorrect or capitals, which would change a Machine's name.
 */
@Composable
@OptIn(ExperimentalMaterial3Api::class)
private fun SearchTopBar(
    query: String,
    onQuery: (String) -> Unit,
    onClose: () -> Unit,
    scrollBehavior: TopAppBarScrollBehavior,
) {
    val focus = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    LaunchedEffect(Unit) { focus.requestFocus() }
    TopAppBar(
        navigationIcon = {
            IconButton(onClick = onClose) {
                Icon(
                    painterResource(R.drawable.session_symbol_arrow_back),
                    contentDescription = stringResource(R.string.machines_search_close),
                )
            }
        },
        title = {
            TextField(
                value = query,
                onValueChange = onQuery,
                modifier = Modifier.fillMaxWidth().focusRequester(focus),
                placeholder = { Text(stringResource(R.string.machines_search_hint)) },
                singleLine = true,
                keyboardOptions = KeyboardOptions(
                    capitalization = KeyboardCapitalization.None,
                    autoCorrectEnabled = false,
                    imeAction = ImeAction.Search,
                ),
                keyboardActions = KeyboardActions(onSearch = { keyboard?.hide() }),
                colors = TextFieldDefaults.colors(
                    focusedContainerColor = Color.Transparent,
                    unfocusedContainerColor = Color.Transparent,
                    focusedIndicatorColor = Color.Transparent,
                    unfocusedIndicatorColor = Color.Transparent,
                ),
            )
        },
        actions = {
            if (query.isNotEmpty()) {
                IconButton(onClick = { onQuery("") }) {
                    Icon(
                        painterResource(R.drawable.ic_close),
                        contentDescription = stringResource(R.string.machines_search_clear),
                    )
                }
            }
        },
        scrollBehavior = scrollBehavior,
    )
}

@Composable
private fun MachineList(
    state: MachineListState,
    source: ListSource?,
    row: @Composable (Machine) -> Unit,
    recentCard: @Composable (Machine) -> Unit,
    onRetry: () -> Unit,
    onConfigure: () -> Unit,
    restoreConfigureFocus: Boolean,
    onConfigureFocusRestored: () -> Unit,
    roomForCenteredNotice: Boolean,
    contentPadding: PaddingValues,
    offlineExpanded: Boolean,
    onToggleOffline: () -> Unit,
    query: String,
) {
    val online = state.machines.filter { it.online }
    val offline = state.machines.filterNot { it.online }
    val noSeeds = (state as? MachineListState.Discovered)?.discovery is Discovery.NoSeeds
    val listState = rememberLazyListState()
    val layoutDirection = LocalLayoutDirection.current
    LaunchedEffect(noSeeds) {
        // Cached rows can appear while Seed settings are still loading. Reveal the notice
        // above those rows even when the lazy list has already anchored to the first row.
        if (noSeeds) listState.scrollToItem(0)
    }
    LazyColumn(
        state = listState,
        modifier = Modifier.fillMaxSize(),
        // The floating Adicionar rises 16 dp above the navigation bar and is 56 dp tall: the last
        // card scrolls clear of it with the same 16 dp to spare.
        contentPadding = PaddingValues(
            start = contentPadding.calculateStartPadding(layoutDirection),
            end = contentPadding.calculateEndPadding(layoutDirection),
            bottom = contentPadding.calculateBottomPadding() + FabHeight + MaterialTheme.spacing.lg * 2,
        ),
        verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.sm),
    ) {
        if (noSeeds) {
            val center = state.machines.isEmpty() && roomForCenteredNotice
            item(key = "no-seeds") {
                NoSeedsNotice(
                    center = center,
                    noMachines = state.machines.isEmpty(),
                    onConfigure = onConfigure,
                    restoreFocus = restoreConfigureFocus,
                    onFocusRestored = onConfigureFocusRestored,
                    modifier = if (center) Modifier.fillParentMaxHeight() else Modifier,
                )
            }
        }
        if (source != null) {
            item(key = "source") { SourceLine(source) }
        }
        if (query.isNotBlank()) {
            // Searching: the matches alone, online and offline together in list order, so a
            // Machine is found whatever its state and the offline section's fold.
            val matches = state.list.matching(query)
            if (matches.isEmpty()) item(key = "no-match") { Hint(stringResource(R.string.machines_search_none, query.trim())) }
            items(matches, key = { "match/${it.name}" }) { row(it) }
            return@LazyColumn
        }
        when (state) {
            is MachineListState.Reading -> Unit
            is MachineListState.Discovering -> item { Discovering() }
            is MachineListState.Discovered -> when (val result = state.discovery) {
                is Discovery.NoSeeds -> Unit
                is Discovery.SeedsUnreadable -> item {
                    DiscoveryFailed(stringResource(R.string.seeds_storage_error), onRetry)
                }
                is Discovery.VpnOff -> {
                    items(result.seedsWithChangedKey, key = { "changed/$it" }) { SeedKeyChanged(it) }
                    item {
                        VpnOffNotice(
                            result.seedsTried.map(MachineDirectory::seedMachine),
                            onRetry,
                            Modifier
                                .then(if (state.machines.isEmpty()) Modifier.fillParentMaxHeight() else Modifier)
                                .padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.lg),
                            illustration = R.drawable.art_vpn_off.takeIf { state.machines.isEmpty() },
                        )
                    }
                }
                is Discovery.Failed -> {
                    items(result.seedsWithChangedKey, key = { "changed/$it" }) { SeedKeyChanged(it) }
                    item {
                        DiscoveryFailed(
                            stringResource(R.string.machines_discovery_failed, result.seedsTried.joinToString(", ")),
                            onRetry,
                        )
                    }
                }
                is Discovery.Found -> {
                    items(result.seedsWithChangedKey, key = { "changed/$it" }) { SeedKeyChanged(it) }
                    if (state.machines.isEmpty()) {
                        item {
                            EmptyState(
                                R.drawable.art_no_machines,
                                title = stringResource(R.string.art_no_machines_title),
                                modifier = Modifier.fillParentMaxHeight(),
                                line = stringResource(R.string.art_no_machines_line),
                            )
                        }
                    } else if (online.isEmpty()) {
                        item { Hint(stringResource(R.string.machines_none_online)) }
                    }
                }
            }
        }
        val recent = state.list.recent.take(RecentShown)
        if (recent.isNotEmpty()) {
            item(key = "recent-header") { SectionHeader(stringResource(R.string.machines_recent_section)) }
            item(key = "recent") {
                Row(
                    modifier = Modifier
                        .horizontalScroll(rememberScrollState())
                        .padding(horizontal = MaterialTheme.spacing.lg),
                    horizontalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.sm),
                ) {
                    recent.forEach { machine -> key(machine.name) { recentCard(machine) } }
                }
            }
        }
        if (state.machines.isNotEmpty()) {
            item(key = "all-header") { SectionHeader(stringResource(R.string.machines_all_section, state.machines.size)) }
        }
        items(online, key = { "online/${it.name}" }) { row(it) }
        if (offline.isNotEmpty()) {
            item { OfflineHeader(offline.size, offlineExpanded, onToggleOffline) }
            if (offlineExpanded) {
                items(offline, key = { "offline/${it.name}" }) { row(it) }
            }
        }
    }
}

/** The extended floating action button's container height, a Material component metric. */
internal val FabHeight = 56.dp

/**
 * "Lista obtida de acorn · há 3 min": where the list came from and how long ago. The
 * same line stands over a list from this run, the cache of an earlier one, or a cached list
 * kept through a failed or VPN-off discovery, so its age always tells how fresh the rows are.
 * The time is read again each time the shown minute would change, and no later than a minute.
 *
 * The line never wraps: a long Seed name ellipsizes and the age stays whole, since the age is
 * what tells a fresh list from a stale one. TalkBack reads the whole sentence, name included.
 */
@Composable
private fun SourceLine(source: ListSource) {
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(source) {
        while (true) {
            now = System.currentTimeMillis()
            val sinceUpdate = (now - source.updatedAt).coerceAtLeast(0)
            delay(MinuteMillis - sinceUpdate % MinuteMillis)
        }
    }
    val ago = updatedAgo(source.updatedAt, now)
    val sentence = stringResource(R.string.machines_source_line, source.seed, ago)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm)
            .clearAndSetSemantics { contentDescription = sentence },
    ) {
        val style = MaterialTheme.typography.bodySmall
        val color = MaterialTheme.colorScheme.onSurfaceVariant
        Text(
            stringResource(R.string.machines_source_from, source.seed),
            modifier = Modifier.weight(1f, fill = false),
            style = style,
            color = color,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        Text(stringResource(R.string.machines_source_age, ago), style = style, color = color, maxLines = 1, softWrap = false)
    }
}

/**
 * How long ago [then] was at [now], both epoch milliseconds, in the largest whole unit: "agora"
 * under a minute (or for a clock set back), then minutes, hours and days.
 */
@Composable
private fun updatedAgo(then: Long, now: Long): String {
    val minutes = (now - then) / MinuteMillis
    return when {
        minutes < 1 -> stringResource(R.string.machines_updated_now)
        minutes < 60 -> pluralStringResource(R.plurals.machines_updated_minutes, minutes.toQuantity(), minutes)
        minutes < 24 * 60 -> (minutes / 60).let { pluralStringResource(R.plurals.machines_updated_hours, it.toQuantity(), it) }
        else -> (minutes / (24 * 60)).let { pluralStringResource(R.plurals.machines_updated_days, it.toQuantity(), it) }
    }
}

private const val MinuteMillis = 60_000L

/** The plural quantity of [this] count; counts past Int's range read as many. */
private fun Long.toQuantity(): Int = coerceAtMost(Int.MAX_VALUE.toLong()).toInt()

@Composable
private fun Discovering() {
    Row(
        modifier = Modifier.padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.lg),
        horizontalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.md),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.dp)
        Text(stringResource(R.string.machines_discovering))
    }
}

@Composable
private fun NoSeedsNotice(
    center: Boolean,
    noMachines: Boolean,
    onConfigure: () -> Unit,
    restoreFocus: Boolean,
    onFocusRestored: () -> Unit,
    modifier: Modifier,
) {
    val title = stringResource(R.string.seeds_empty)
    val action = stringResource(R.string.machines_seeds_action)
    val focus = remember { FocusRequester() }
    LaunchedEffect(restoreFocus) {
        if (restoreFocus) {
            focus.requestFocus()
            onFocusRestored()
        }
    }
    val configure: @Composable () -> Unit = {
        val buttonModifier = Modifier.focusRequester(focus).semantics { contentDescription = action }
        val label: @Composable () -> Unit = {
            Text(stringResource(R.string.seeds_configure), Modifier.clearAndSetSemantics {})
        }
        if (noMachines) {
            Button(onClick = onConfigure, modifier = buttonModifier) { label() }
        } else {
            FilledTonalButton(onClick = onConfigure, modifier = buttonModifier) { label() }
        }
    }
    if (center) {
        EmptyState(R.drawable.art_no_machines, title, modifier, action = configure)
    } else {
        Column(
            modifier.fillMaxWidth().padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.lg),
            verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.sm),
        ) {
            Text(title, style = MaterialTheme.typography.titleMedium)
            configure()
        }
    }
}

@Composable
private fun DiscoveryFailed(message: String, onRetry: () -> Unit) {
    Surface(
        color = MaterialTheme.colorScheme.errorContainer,
        shape = MaterialTheme.shapes.medium,
        modifier = Modifier.fillMaxWidth().padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.lg),
    ) {
        Column(modifier = Modifier.padding(MaterialTheme.spacing.lg), verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.md)) {
            Text(
                message,
                color = MaterialTheme.colorScheme.onErrorContainer,
            )
            Button(onClick = onRetry) { Text(stringResource(R.string.machines_retry)) }
        }
    }
}

/** The Seed named [seed] presented a host key other than its pinned one, so its answer was not used. */
@Composable
private fun SeedKeyChanged(seed: String) {
    Surface(
        color = MaterialTheme.colorScheme.errorContainer,
        shape = MaterialTheme.shapes.medium,
        modifier = Modifier.fillMaxWidth().padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm),
    ) {
        Text(
            stringResource(R.string.machines_seed_key_changed, seed),
            color = MaterialTheme.colorScheme.onErrorContainer,
            modifier = Modifier.padding(MaterialTheme.spacing.lg),
        )
    }
}

@Composable
private fun Hint(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm),
    )
}

/** A section's title in the list, announced by TalkBack as a heading. */
@Composable
private fun SectionHeader(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.titleSmall,
        color = MaterialTheme.colorScheme.primary,
        modifier = Modifier
            .fillMaxWidth()
            .padding(
                start = MaterialTheme.spacing.lg,
                end = MaterialTheme.spacing.lg,
                top = MaterialTheme.spacing.lg,
                bottom = MaterialTheme.spacing.xs,
            )
            .semantics { heading() },
    )
}

@Composable
private fun OfflineHeader(count: Int, expanded: Boolean, onToggle: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onToggle)
            .padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.lg),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            stringResource(R.string.machines_offline_section, count),
            style = MaterialTheme.typography.titleSmall,
            modifier = Modifier.weight(1f),
        )
        Text(
            stringResource(if (expanded) R.string.machines_offline_hide else R.string.machines_offline_show),
            style = MaterialTheme.typography.labelLarge,
            color = MaterialTheme.colorScheme.primary,
        )
    }
}

/**
 * A Machine as a card: its system's symbol with the status dot on the corner, the name, and one
 * line with the tailnet address and the Login user. A tap opens a Session — the card's one primary
 * action; Arquivos is the folder icon button, and Opções (plus Remover for a manual Machine) sit
 * in the card's menu.
 *
 * The texts share what the symbol and the two 48 dp buttons leave, and each ellipsizes in it, so a
 * long name never pushes an action off the card. On a 360 dp screen that is just enough for the
 * longest tailnet address with a default Login user, which is why the line is 11 sp, untracked,
 * and the card's own padding is tight.
 */
@Composable
private fun MachineCard(
    machine: Machine,
    accessFont: FontFamily,
    onOpen: (Machine) -> Unit,
    onOptions: (Machine) -> Unit,
    onFiles: (Machine) -> Unit,
    onRemote: (Machine) -> Unit,
    openSessionCount: Int,
    onNewSession: (Machine) -> Unit,
    onRemove: (Machine) -> Unit,
) {
    CardSurface(
        onClick = { onOpen(machine) },
        modifier = Modifier.fillMaxWidth().padding(horizontal = MaterialTheme.spacing.lg),
    ) {
        Row(
            modifier = Modifier.padding(start = MaterialTheme.spacing.sm, top = MaterialTheme.spacing.sm, bottom = MaterialTheme.spacing.sm),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            SystemTile(machine)
            Column(modifier = Modifier.weight(1f).padding(start = MaterialTheme.spacing.sm)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        machine.name,
                        modifier = Modifier.weight(1f, fill = false),
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (machine.manual) {
                        Spacer(Modifier.width(MaterialTheme.spacing.sm))
                        ManualTag()
                    }
                    if (openSessionCount > 0) {
                        Spacer(Modifier.width(MaterialTheme.spacing.sm))
                        OpenSessionMark(openSessionCount)
                    }
                }
                AccessLine(machine, accessFont)
            }
            IconButton(onClick = { onFiles(machine) }) {
                Icon(
                    painterResource(R.drawable.ic_folder),
                    contentDescription = stringResource(R.string.files_open),
                )
            }
            CardMenu(machine, onNewSession, onOptions, onRemove, onRemote)
        }
    }
}

/**
 * A recent Machine, compact enough for two and a half to show on a phone: the symbol, the name
 * and the Login user. A tap opens a Session, as on its card in the full list, which keeps the
 * other actions.
 */
@Composable
private fun RecentCard(machine: Machine, openSessionCount: Int, onOpen: (Machine) -> Unit) {
    CardSurface(onClick = { onOpen(machine) }, modifier = Modifier.width(RecentCardWidth)) {
        Column(
            modifier = Modifier.padding(MaterialTheme.spacing.md),
            verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.xs),
        ) {
            Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                SystemTile(machine)
                if (openSessionCount > 0) {
                    Spacer(Modifier.weight(1f))
                    OpenSessionMark(openSessionCount)
                }
            }
            Text(
                machine.name,
                style = MaterialTheme.typography.titleSmall,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            if (machine.loginUser.isNotBlank()) {
                val login = stringResource(R.string.machine_login_spoken, machine.loginUser)
                Text(
                    machine.loginUser,
                    modifier = Modifier.semantics { contentDescription = login },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

private val RecentCardWidth = 144.dp

/** The list's card. Its border only decorates: the whole card is the control. */
@Composable
private fun CardSurface(onClick: () -> Unit, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Surface(
        onClick = onClick,
        modifier = modifier,
        shape = MaterialTheme.shapes.large,
        color = MaterialTheme.colorScheme.surfaceContainerLowest,
        contentColor = MaterialTheme.colorScheme.onSurface,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        content = content,
    )
}

/**
 * The Machine's system as a neutral symbol, never a vendor's logo, with the status dot on
 * its corner. TalkBack reads both as words. A manual Machine, whose system and status no Seed
 * reports, has a generic symbol and no dot.
 */
@Composable
private fun SystemTile(machine: Machine) {
    Box {
        Surface(
            shape = MaterialTheme.shapes.medium,
            color = MaterialTheme.colorScheme.surfaceContainer,
            contentColor = MaterialTheme.colorScheme.onSurfaceVariant,
        ) {
            Icon(
                painterResource(
                    when (machine.os) {
                        MachineOs.LINUX -> R.drawable.machine_list_symbol_linux
                        MachineOs.MACOS -> R.drawable.machine_list_symbol_macos
                        null -> R.drawable.machine_list_symbol_unknown_os
                    },
                ),
                contentDescription = when (machine.os) {
                    MachineOs.LINUX -> stringResource(R.string.os_linux)
                    MachineOs.MACOS -> stringResource(R.string.os_macos)
                    null -> null
                },
                modifier = Modifier.padding(MaterialTheme.spacing.sm).size(24.dp),
            )
        }
        StatusDot(machine.status, Modifier.align(Alignment.BottomEnd))
    }
}

/** Filled online, hollow offline, so the status never rides on colour alone. */
@Composable
private fun StatusDot(status: MachineStatus, modifier: Modifier = Modifier) {
    if (status == MachineStatus.UNKNOWN) return
    val online = status == MachineStatus.ONLINE
    val description = stringResource(if (online) R.string.machine_online else R.string.machine_offline)
    Box(
        // A ring of the card's own colour separates the dot from the tile it overlaps.
        modifier = modifier
            .size(14.dp)
            .background(MaterialTheme.colorScheme.surfaceContainerLowest, CircleShape)
            .padding(2.dp)
            .then(
                if (online) Modifier.background(MaterialTheme.tailtermColors.online, CircleShape)
                else Modifier.border(2.dp, MaterialTheme.tailtermColors.offline, CircleShape),
            )
            .semantics { contentDescription = description },
    )
}

/** Marks a Machine the owner added by hand. */
@Composable
private fun ManualTag() {
    val description = stringResource(R.string.machine_manual)
    Surface(
        shape = MaterialTheme.shapes.extraSmall,
        color = MaterialTheme.colorScheme.secondaryContainer,
        contentColor = MaterialTheme.colorScheme.onSecondaryContainer,
    ) {
        Text(
            stringResource(R.string.machine_manual_tag),
            modifier = Modifier
                .padding(horizontal = MaterialTheme.spacing.xs)
                .semantics { contentDescription = description },
            style = MaterialTheme.typography.labelSmall,
            maxLines = 1,
        )
    }
}

/** "100.64.0.7 · alex": the address, unless it is the name itself, and the Login user. */
@Composable
private fun AccessLine(machine: Machine, font: FontFamily) {
    val address = machine.rowAddress
    if (machine.loginUser.isBlank() && address == null) return
    val spoken = if (machine.loginUser.isBlank()) address.orEmpty()
    else if (address == null) stringResource(R.string.machine_login_spoken, machine.loginUser)
    else stringResource(R.string.machine_access_spoken, address, machine.loginUser)
    Text(
        when {
            machine.loginUser.isBlank() -> address.orEmpty()
            address == null -> machine.loginUser
            else -> stringResource(R.string.machine_access, address, machine.loginUser)
        },
        modifier = Modifier.semantics { contentDescription = spoken },
        style = MaterialTheme.typography.labelSmall.copy(fontFamily = font, letterSpacing = 0.sp),
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        maxLines = 1,
        overflow = TextOverflow.Ellipsis,
    )
}

@Composable
private fun CardMenu(
    machine: Machine,
    onNewSession: (Machine) -> Unit,
    onOptions: (Machine) -> Unit,
    onRemove: (Machine) -> Unit,
    onRemote: (Machine) -> Unit,
) {
    var open by rememberSaveable { mutableStateOf(false) }
    Box {
        IconButton(onClick = { open = true }) {
            Icon(
                painterResource(R.drawable.ic_more_vert),
                contentDescription = stringResource(R.string.machine_row_overflow, machine.name),
            )
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            DropdownMenuItem(
                text = { Text(stringResource(R.string.machine_new_session)) },
                onClick = {
                    open = false
                    onNewSession(machine)
                },
            )
            DropdownMenuItem(
                text = { Text(stringResource(R.string.remote_title)) },
                onClick = {
                    open = false
                    onRemote(machine)
                },
            )
            DropdownMenuItem(
                text = { Text(stringResource(R.string.machine_options)) },
                onClick = {
                    open = false
                    onOptions(machine)
                },
            )
            if (machine.manual) {
                DropdownMenuItem(
                    text = { Text(stringResource(R.string.machine_remove)) },
                    onClick = {
                        open = false
                        onRemove(machine)
                    },
                )
            }
        }
    }
}

/**
 * The terminal glyph of a Machine with open Sessions, tinted as secondary text so it reads in
 * either scheme; the count sits next to it only above one. The glyph speaks its count through
 * TalkBack: the card's own click merges its descendants, so the icon's description joins the
 * Machine's name and access line in one reading.
 */
@Composable
private fun OpenSessionMark(count: Int) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(
            painterResource(R.drawable.ic_terminal),
            contentDescription = pluralStringResource(R.plurals.sessions_open_count, count, count),
            modifier = Modifier.size(16.dp),
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        if (count > 1) {
            Spacer(Modifier.width(MaterialTheme.spacing.xs))
            Text(
                count.toString(),
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/** "Sessões (2)": how many Sessions are open, ended tabs included, and the way back to them. */
@Composable
private fun SessionsChip(count: Int, onClick: () -> Unit) {
    val description = pluralStringResource(R.plurals.sessions_open_count, count, count)
    Surface(
        onClick = onClick,
        // Drawn compact; the clickable Surface keeps its touch target at 48 dp.
        modifier = Modifier.semantics { contentDescription = description },
        shape = CircleShape,
        color = MaterialTheme.colorScheme.primaryContainer,
        contentColor = MaterialTheme.colorScheme.onPrimaryContainer,
    ) {
        Row(
            modifier = Modifier
                .heightIn(min = 32.dp)
                .padding(horizontal = MaterialTheme.spacing.md),
            horizontalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.xs),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(painterResource(R.drawable.ic_terminal), contentDescription = null, modifier = Modifier.size(16.dp))
            Text(stringResource(R.string.machines_sessions_chip, count), style = MaterialTheme.typography.labelMedium, maxLines = 1)
        }
    }
}
