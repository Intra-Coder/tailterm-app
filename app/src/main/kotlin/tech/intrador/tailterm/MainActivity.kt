package tech.intrador.tailterm

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalResources
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat
import androidx.lifecycle.viewmodel.compose.viewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import tech.intrador.tailterm.machines.AddMachineSheet
import tech.intrador.tailterm.machines.FabHeight
import tech.intrador.tailterm.machines.MachineListScreen
import tech.intrador.tailterm.machines.MachineListViewModel
import tech.intrador.tailterm.machines.MachineOptionsSheet
import tech.intrador.tailterm.machines.OptionsSave
import tech.intrador.tailterm.machines.MachineShortcuts
import tech.intrador.tailterm.machines.SeedSettingsScreen
import tech.intrador.tailterm.session.ExtraKeysSettingsScreen
import tech.intrador.tailterm.session.SessionRegistry
import tech.intrador.tailterm.session.SessionTabsScreen
import tech.intrador.tailterm.theme.TailtermTheme
import tech.intrador.tailterm.theme.spacing
import tech.intrador.tailterm.files.FilesScreen
import tech.intrador.tailterm.files.FilesNavigationViewModel
import tech.intrador.tailterm.files.FileBrowserServices
import tech.intrador.tailterm.files.FilesVisit
import tech.intrador.tailterm.remote.RemoteNavigationViewModel
import tech.intrador.tailterm.remote.RemoteScreen
import tech.intrador.tailterm.remote.RemoteSessionOpener
import tech.intrador.tailterm.remote.RemoteVisit

class MainActivity : ComponentActivity() {
    private val notificationPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) {}

    /** The Machine name of a launcher shortcut not yet handled, or null. */
    private val shortcutMachine = MutableStateFlow<String?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // A recreated activity (rotation, dark mode) was already taken to the shortcut's Session.
        if (savedInstanceState == null) shortcutMachine.value = MachineShortcuts.machineName(intent)
        enableEdgeToEdge()
        setContent {
            TailtermTheme {
                val app = application as TailtermApplication
                TailtermApp(
                    app.sessions,
                    app.fileBrowser,
                    app.extraKeys,
                    app.remoteSessions,
                    ::requestNotificationPermission,
                    onChromeVisibility = ::setChrome,
                    shortcutMachine = shortcutMachine,
                    onShortcutHandled = { shortcutMachine.value = null },
                )
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        MachineShortcuts.machineName(intent)?.let { shortcutMachine.value = it }
    }

    /** [session] is the dark terminal; every screen draws its own top bar, so the window has none. */
    private fun setChrome(session: Boolean) {
        // Icons on both bars are light over the dark terminal; on the other screens they follow
        // the system's mode, as the theme does. enableEdgeToEdge sets the same at launch.
        val night = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
        val darkIcons = !session && !night
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.isAppearanceLightStatusBars = darkIcons
        controller.isAppearanceLightNavigationBars = darkIcons
    }

    private fun requestNotificationPermission() {
        val app = application as TailtermApplication
        if (Build.VERSION.SDK_INT >= 33 && !app.notificationPermissionRequested &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            app.notificationPermissionRequested = true
            notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }
}

@Composable
private fun TailtermApp(
    sessions: SessionRegistry,
    fileBrowser: FileBrowserServices,
    extraKeysStore: ExtraKeysStore,
    remoteSessions: RemoteSessionOpener,
    onSessionOpened: () -> Unit,
    onChromeVisibility: (session: Boolean) -> Unit,
    shortcutMachine: StateFlow<String?>,
    onShortcutHandled: () -> Unit,
    machines: MachineListViewModel = viewModel(),
) {
    val tabs by sessions.tabs.collectAsState()
    val machineList by machines.state.collectAsState()
    val extraKeys by extraKeysStore.layout.collectAsState(ExtraKeysLayout.Default)
    val filesNavigation: FilesNavigationViewModel = viewModel()
    val filesVisit = filesNavigation.visit
    val remoteNavigation: RemoteNavigationViewModel = viewModel()
    val remoteVisit = remoteNavigation.visit
    var selectedId by rememberSaveable { mutableStateOf<Int?>(null) }
    val current = selectedId?.let { id -> tabs.firstOrNull { it.id == id } ?: tabs.lastOrNull() }
    LaunchedEffect(selectedId, current?.id) {
        if (selectedId != null) selectedId = current?.id
    }
    LaunchedEffect(current?.id) {
        // Showing counts as use whether the owner picked the tab or it surfaced when a
        // neighbour closed: a tap on a Machine resumes the Session used most recently.
        current?.let(sessions::touch)
    }

    // Keep the open options sheet and its draft through rotation or a theme change.
    var optionsMachine by rememberSaveable(stateSaver = savedMachine) { mutableStateOf<Machine?>(null) }
    var requestedDestination by rememberSaveable { mutableStateOf<MachineDestination?>(null) }

    fun requestLogin(machine: Machine, destination: MachineDestination) {
        requestedDestination = destination
        optionsMachine = machine
    }

    fun openFiles(machine: Machine) {
        if (machine.loginUser.isBlank()) requestLogin(machine, MachineDestination.FILES) else filesNavigation.open(machine)
    }

    fun newSession(machine: Machine) {
        if (machine.loginUser.isBlank()) {
            requestLogin(machine, MachineDestination.SESSION)
            return
        }
        selectedId = sessions.open(machine).id
        machines.opened(machine)
        onSessionOpened()
    }

    /**
     * A tap on a Machine's card: back to its most recently used Session when it has one — an
     * ended tab included, so the owner reads its notice instead of losing it behind a new
     * terminal — and a fresh Session otherwise. "Nova sessão" in the card's menu calls
     * [newSession] instead, the explicit way to open one more.
     */
    fun open(machine: Machine) {
        val resumable = sessions.mostRecent(machine)
        if (resumable != null) {
            selectedId = resumable.id
            machines.opened(machine)
        } else {
            newSession(machine)
        }
    }

    val scope = rememberCoroutineScope()
    var settingsOpen by rememberSaveable { mutableStateOf(false) }
    var openedFromConfigure by rememberSaveable { mutableStateOf(false) }
    var restoreConfigureFocus by rememberSaveable { mutableStateOf(false) }
    fun closeSeedSettings() {
        settingsOpen = false
        restoreConfigureFocus = openedFromConfigure
        openedFromConfigure = false
    }
    var extraKeysOpen by rememberSaveable { mutableStateOf(false) }
    val editing = optionsMachine
    // The screen the state selects, in the order of precedence the screens have always had.
    // Defaults are the state as it is, so Back's destination below is this with Back's one change.
    fun screenFor(
        remote: RemoteVisit? = remoteVisit,
        visit: FilesVisit? = filesVisit,
        keys: Boolean = extraKeysOpen,
        tab: SessionRegistry.Tab? = current,
        seeds: Boolean = settingsOpen,
    ): Screen = when {
        remote != null -> Screen.Remote(remote)
        visit != null -> Screen.Files(visit)
        keys -> Screen.ExtraKeys
        tab == null && seeds -> Screen.Seeds
        tab == null -> Screen.Machines
        else -> Screen.Session(tab)
    }
    val screen = screenFor()
    // The Machine list's two sheets are drawn over the screens, below, and only over the list.
    var addSheetOpen by rememberSaveable { mutableStateOf(false) }
    val machineListShown = screen == Screen.Machines
    // Leaving the list leaves no stale open sheet behind.
    LaunchedEffect(machineListShown) { if (!machineListShown) addSheetOpen = false }
    val sheetShown = machineListShown && (addSheetOpen || editing != null)
    // A launcher shortcut opens or resumes its Machine's Session, as a tap on the list does. A
    // warm shortcut can find the owner in the File browser, a settings screen or a sheet, where
    // unsaved text or a draft may sit, and a shortcut is no consent to drop them: the request waits —
    // through recreation too — and goes on once the owner has left that screen by its own
    // guarded way out (its back arrow, Back, Salvar, its discard prompt, the sheet closing or
    // adding). Nothing is closed, replaced or kept alive out of sight on the request's behalf.
    val resources = LocalResources.current
    val shortcut by shortcutMachine.collectAsState()
    var waitingShortcut by rememberSaveable { mutableStateOf<String?>(null) }
    // Counts the requests, so asking again for the Machine already waiting shows the notice again.
    var shortcutRequests by rememberSaveable { mutableIntStateOf(0) }
    // Every screen but a Session and the bare Machine list may hold unsaved work; "Teclas extras"
    // holds a draft too, and is shown over a Session as well as without one.
    val shortcutBlocked = when (screen) {
        is Screen.Files, Screen.ExtraKeys, Screen.Seeds, is Screen.Remote -> true
        Screen.Machines -> sheetShown
        is Screen.Session -> false
    }
    // The app's one snackbar. It never takes a screen's place: nothing under it is closed.
    val notices = remember { SnackbarHostState() }
    fun missing(name: String) {
        scope.launch {
            notices.currentSnackbarData?.dismiss()
            notices.showSnackbar(resources.getString(R.string.machine_shortcut_missing, name))
        }
    }
    LaunchedEffect(shortcut) {
        val name = shortcut ?: return@LaunchedEffect
        // Resolved against the list as the phone has it, cached or answered: a shortcut pinned
        // or offered before its Machine left the list opens nothing and says why.
        if (machines.named(name) == null) {
            missing(name)
        } else {
            // A newer shortcut replaces one still waiting: the owner asked for this Machine last.
            waitingShortcut = name
            shortcutRequests++
        }
        onShortcutHandled()
    }
    LaunchedEffect(waitingShortcut, shortcutRequests, shortcutBlocked) {
        val name = waitingShortcut ?: return@LaunchedEffect
        if (shortcutBlocked) {
            // Leaving the screen cancels this effect, which takes the notice away with it.
            notices.currentSnackbarData?.dismiss()
            notices.showSnackbar(
                resources.getString(R.string.machine_shortcut_waiting, name),
                duration = SnackbarDuration.Long,
            )
            return@LaunchedEffect
        }
        // Resolved again: the Machine may have been removed while the request waited.
        val machine = machines.named(name)
        waitingShortcut = null
        if (machine == null) missing(name) else open(machine)
    }
    val removalFailure by machines.removalFailure.collectAsState()
    LaunchedEffect(removalFailure) {
        val failure = removalFailure ?: return@LaunchedEffect
        notices.currentSnackbarData?.dismiss()
        notices.showSnackbar(
            resources.getString(R.string.remove_machine_failed, failure.machine),
            duration = SnackbarDuration.Long,
        )
        // Only now: a recreation while the notice was up shows it again.
        machines.removalFailureShown(failure)
    }
    SideEffect { onChromeVisibility(screen is Screen.Session) }
    // Back leads where it always has. A screen that keeps Back to itself — a draft to discard,
    // the File browser's own steps — still handles it first; the Machine list leaves the app.
    val back = when (screen) {
        is Screen.Remote -> ScreenBack(screenFor(remote = null), remoteNavigation::close)
        is Screen.Files -> ScreenBack(screenFor(visit = null), filesNavigation::close)
        Screen.ExtraKeys -> ScreenBack(screenFor(keys = false)) { extraKeysOpen = false }
        Screen.Seeds -> ScreenBack(screenFor(seeds = false), ::closeSeedSettings)
        is Screen.Session -> ScreenBack(screenFor(tab = null)) { selectedId = null }
        Screen.Machines -> null
    }
    CompositionLocalProvider(LocalAppNotices provides notices) {
        Box(Modifier.fillMaxSize()) {
            ScreenTransitions(screen, back, key = Screen::key) { shown ->
                when (shown) {
                    is Screen.Remote -> RemoteScreen(
                        visit = shown.visit,
                        sessions = remoteSessions,
                        onLeave = remoteNavigation::close,
                    )
                    is Screen.Files -> FilesScreen(
                        visit = shown.visit,
                        services = fileBrowser,
                        onLeave = filesNavigation::close,
                    )
                    // Opened from a Session's menu; Back goes through the screen, which asks before discarding.
                    Screen.ExtraKeys -> ExtraKeysSettingsScreen(
                        store = extraKeysStore,
                        onBack = { extraKeysOpen = false },
                        onSaved = { extraKeysOpen = false },
                    )
                    // Back goes through the screen itself, which asks before discarding changes.
                    Screen.Seeds -> SeedSettingsScreen(
                        store = machines.seedStore,
                        focusOnOpen = openedFromConfigure,
                        onBack = ::closeSeedSettings,
                        onSaved = {
                            machines.refreshAfterSeedEdit()
                            settingsOpen = false
                            openedFromConfigure = false
                            restoreConfigureFocus = false
                        },
                    )
                    Screen.Machines -> MachineListScreen(
                        state = machineList,
                        onOpen = ::open,
                        onRetry = machines::discover,
                        onOptions = { optionsMachine = it },
                        onSettings = { settingsOpen = true },
                        onConfigure = {
                            openedFromConfigure = true
                            settingsOpen = true
                        },
                        restoreConfigureFocus = restoreConfigureFocus,
                        onConfigureFocusRestored = { restoreConfigureFocus = false },
                        onFiles = ::openFiles,
                        onRemote = { remoteNavigation.open(it) },
                        openSessions = tabs,
                        // The Session bar shows them all; the one used last is where the owner was.
                        onOpenSessions = { selectedId = tabs.maxByOrNull { it.lastUsed }?.id },
                        onNewSession = ::newSession,
                        onAdd = { addSheetOpen = true },
                        onRemove = machines::removeManual,
                    )
                    is Screen.Session -> {
                        val tab = shown.tab
                        SessionTabsScreen(
                            // A tab closed under the transition out still draws as the one it showed.
                            tabs = if (tab in tabs) tabs else listOf(tab),
                            current = tab,
                            onSelect = { selectedId = it.id },
                            onMachines = { selectedId = null },
                            onReconnect = { sessions.reconnect(tab) },
                            onClose = {
                                val index = tabs.indexOf(tab)
                                selectedId = (tabs.getOrNull(index + 1) ?: tabs.getOrNull(index - 1))?.id
                                sessions.close(tab)
                            },
                            onCancelApproval = {
                                // A first Session was opened from the Machine list; take the owner back there.
                                if (tab.session.cancelApproval()) {
                                    selectedId = null
                                    sessions.close(tab)
                                }
                            },
                            onFiles = { filesNavigation.open(it) },
                            extraKeys = extraKeys,
                            onExtraKeys = { extraKeysOpen = true },
                        )
                    }
                }
            }
            if (!sheetShown) {
                AppNotices(
                    Modifier
                        .align(Alignment.BottomCenter)
                        .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom))
                        // Over the list it stays clear of Adicionar.
                        .padding(bottom = if (machineListShown) FabHeight + MaterialTheme.spacing.lg else 0.dp),
                )
            }
        }
        // Outside ScreenTransitions: see MachineSheet.
        if (machineListShown && addSheetOpen) {
            AddMachineSheet(
                onAdd = machines::addManual,
                onClose = { addSheetOpen = false },
                defaultLoginUser = machineList.loginDefaults.forOs(null),
            )
        }
        if (machineListShown && editing != null) {
            key(editing.name) {
                MachineOptionsSheet(
                    machine = editing,
                    openSessionCount = tabs.count { it.machine.name == editing.name },
                    load = { machines.optionsFor(editing) },
                    saves = machines.optionsSave,
                    save = { machines.saveOptions(editing, it) },
                    defaultLoginUser = machineList.loginDefaults.forOs(editing.os),
                    focusLogin = requestedDestination != null,
                    onRemove = { machines.removeManual(editing) },
                    onClose = {
                        val destination = requestedDestination
                        val saved = (machines.optionsSave.value as? OptionsSave.Done)?.machine
                        requestedDestination = null
                        optionsMachine = null
                        machines.optionsClosed()
                        if (saved != null && saved.loginUser.isNotBlank()) {
                            when (destination) {
                                MachineDestination.SESSION -> newSession(saved)
                                MachineDestination.FILES -> openFiles(saved)
                                null -> Unit
                            }
                        }
                    },
                )
            }
        }
    }
}

private enum class MachineDestination { SESSION, FILES }

/** A Machine in saved instance state, in the cached list's encoding; public data only. */
private val savedMachine = Saver<Machine?, String>(
    save = { machine -> machine?.let { MachineCacheJson.encode(listOf(it)) } },
    restore = { MachineCacheJson.decode(it).single() },
)

/**
 * The app's screens, as [ScreenTransitions] moves between them. A key names a screen for the
 * transitions and for the state saved inside it, so it stays stable across recreation: another
 * Session tab is the same screen.
 */
private sealed interface Screen {
    val key: Any

    data object Machines : Screen {
        override val key get() = "machines"
    }

    data class Session(val tab: SessionRegistry.Tab) : Screen {
        override val key get() = "session"
    }

    /** One visit to the File browser; a new visit is a new screen. */
    data class Files(val visit: FilesVisit) : Screen {
        override val key get() = visit
    }

    /** One visit to a Machine's remote screen; a new visit is a new screen. */
    data class Remote(val visit: RemoteVisit) : Screen {
        override val key get() = visit
    }

    data object Seeds : Screen {
        override val key get() = "seeds"
    }

    /** "Teclas extras", over a Session or without one. */
    data object ExtraKeys : Screen {
        override val key get() = "extra-keys"
    }
}
