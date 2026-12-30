package tech.intrador.tailterm

import android.app.Activity
import android.app.Application
import android.os.Bundle
import java.io.File
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import tech.intrador.tailterm.files.FileBrowserServices
import tech.intrador.tailterm.files.RemoteFileCache
import tech.intrador.tailterm.files.RemoteFilesConnector
import tech.intrador.tailterm.machines.MachineShortcuts
import tech.intrador.tailterm.remote.RemoteSessionOpener
import tech.intrador.tailterm.remote.remoteConnector
import tech.intrador.tailterm.session.SessionService
import tech.intrador.tailterm.session.SshSessionConnector
import tech.intrador.tailterm.storage.AndroidExtraKeysStore
import tech.intrador.tailterm.storage.AndroidSeedStore
import tech.intrador.tailterm.storage.DataStoreEditorDraftStore
import tech.intrador.tailterm.storage.DataStoreManualMachineStore
import tech.intrador.tailterm.storage.MachineCacheStore
import tech.intrador.tailterm.storage.DataStoreRecentMachineStore
import tech.intrador.tailterm.storage.PreferencesMachineOptionsStore
import tech.intrador.tailterm.storage.hostKeyStore

class TailtermApplication : Application() {
    internal val routes by lazy { TailnetRouteObserver(this) }
    private val hostKeys by lazy { hostKeyStore() }
    private val manualMachines by lazy { DataStoreManualMachineStore(this) }

    /** Shared by the directory and everything that connects, so a removed Machine stays forgotten. */
    private val records by lazy { MachineRecords(manualMachines) }
    internal val connector by lazy {
        SshSessionConnector(hostKeys = hostKeys, routeObservation = routes::observe, records = records)
    }

    /**
     * Opens one remote screen attempt with a dialer bound to that attempt's route-loss callback.
     * The core's own route observation stays the early UI classification; the dialer performs the
     * verified VPN route and socket-origin check before returning the VncLink.
     */
    internal val remoteSessions by lazy {
        RemoteSessionOpener { destination, onRouteLost ->
            remoteConnector(routes, onRouteLost).open(destination)
        }
    }

    /** The one private download cache, exposed to other apps only through the FileProvider. */
    private val downloadCache: File by lazy { RemoteFileCache.directory(cacheDir) }

    /** Completes once the cache from a previous run has been emptied; downloads wait for it. */
    private val cacheReady = CompletableDeferred<Unit>()

    /** The editor's unsaved drafts: every visit keeps them and removing a Machine forgets its own. */
    private val drafts by lazy { DataStoreEditorDraftStore(this) }

    /** What every file browser visit uses: its connector, the download cache and its readiness. */
    internal val fileBrowser by lazy {
        FileBrowserServices(
            connector = RemoteFilesConnector(hostKeys = hostKeys, routeObservation = routes::observe, records = records),
            downloadCache = downloadCache,
            downloadCacheReady = cacheReady,
            drafts = drafts,
            records = records,
        )
    }

    /** The launcher shortcuts to recent Machines, which follow [directory]'s recent Machines. */
    internal val machineShortcuts by lazy { MachineShortcuts(this) }

    private val startupScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    internal val seedStore by lazy { AndroidSeedStore(this) }

    /** The owner's extra keys, shared by every Session. */
    internal val extraKeys: ExtraKeysStore by lazy { AndroidExtraKeysStore(this) }

    /** The one Machine directory: the Machine list and every reconnect read it. */
    internal val directory by lazy {
        MachineDirectory(
            seedQuery = connector.seedQuery,
            seedStore = seedStore,
            allowLegacyLoginUsers = { seedStore.settings().usesLegacyLogin },
            cache = MachineCacheStore(this),
            machineOptions = PreferencesMachineOptionsStore(this),
            hostKeys = hostKeys,
            manualMachines = manualMachines,
            recentMachines = DataStoreRecentMachineStore(this),
            drafts = drafts,
            records = records,
        )
    }
    val sessions by lazy { SessionService.registry(this, connector, directory::current) { inForeground } }
    var notificationPermissionRequested = false

    /** True while an activity of the app is started, that is, visible to the owner. */
    private val inForeground get() = startedActivities > 0
    private var startedActivities = 0

    override fun onCreate() {
        super.onCreate()
        val cache = downloadCache
        startupScope.launch {
            // Nothing from the previous run survives a start. When the device runs low on storage,
            // Android itself evicts cache files oldest first, so no low-storage receiver is needed.
            try {
                cache.deleteRecursively()
            } finally {
                cacheReady.complete(Unit)
            }
        }
        publishMachineShortcuts()
        registerActivityLifecycleCallbacks(object : ActivityLifecycleCallbacks {
            override fun onActivityStarted(activity: Activity) {
                // Live Sessions whose service could not start in the background get it now.
                if (startedActivities++ == 0) sessions.onForeground()
            }

            override fun onActivityStopped(activity: Activity) {
                startedActivities--
            }

            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
            override fun onActivityResumed(activity: Activity) = Unit
            override fun onActivityPaused(activity: Activity) = Unit
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
            override fun onActivityDestroyed(activity: Activity) = Unit
        })
    }

    /**
     * Keeps the launcher shortcuts on the directory's recent Machines for as long as the process
     * lives: opening a Machine, a removal and a refresh that drops a Machine all publish a new
     * list. The placeholder published before the cache is read is skipped, so a start never
     * wipes the shortcuts the last run left.
     */
    private fun publishMachineShortcuts() {
        startupScope.launch {
            directory.listed
                .filter { it !== MachineList.EMPTY }
                .map { it.recent }
                .distinctUntilChanged { old, new -> old.map(Machine::name) == new.map(Machine::name) }
                .collect(machineShortcuts::publish)
        }
    }
}
