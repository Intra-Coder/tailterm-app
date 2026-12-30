package tech.intrador.tailterm.files

import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/** At most this much typing is lost when the app ends without warning, and typing writes no more often. */
private val WRITE_INTERVAL = 1.seconds

/**
 * Keeps the open editor's unsaved text in [store] for the Machine named [machine]. A store that
 * fails only means there is no draft: it never gets in the way of opening, editing or saving a
 * file. Call from the serial dispatcher of [scope]; the store is used off it.
 */
internal class FileBrowserDrafts(
    private val scope: CoroutineScope,
    private val store: EditorDraftStore,
    private val machine: String,
) {
    /**
     * What the end of a visit writes or forgets must finish after [scope] is cancelled. Not on
     * the IO dispatcher: [enqueue] starts on the caller's thread, and only a change of dispatcher
     * in [inOrder] takes the store off it.
     */
    private val storeScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    /** Held by one use of [store] at a time, in the order they were asked for. */
    private val order = Mutex()

    /** The newest text not handed to [store] yet, with its path. */
    private var pending: Pair<String, EditorDraft>? = null
    private var writing: Job? = null

    /** The draft kept for the file at [path]; null when there is none or it cannot be read. */
    suspend fun load(path: String): EditorDraft? = inOrder { store.load(machine, path) }

    /** Keeps [draft] for the file at [path], within [WRITE_INTERVAL]. */
    fun keep(path: String, draft: EditorDraft) {
        pending = path to draft
        if (writing?.isActive == true) return
        writing = scope.launch {
            delay(WRITE_INTERVAL)
            flush()
        }
    }

    /** Writes what [keep] still holds now, as when the visit ends. */
    fun flush() {
        val (path, draft) = pending ?: return
        pending = null
        enqueue { store.save(machine, path, draft) }
    }

    /** Forgets the draft of the file at [path]. */
    fun discard(path: String) {
        pending = null
        enqueue { store.remove(machine, path) }
    }

    /** Undispatched, so uses take their turn in [order] as they are asked for. */
    private fun enqueue(use: suspend () -> Unit) {
        storeScope.launch(start = CoroutineStart.UNDISPATCHED) { inOrder(use) }
    }

    private suspend fun <T> inOrder(use: suspend () -> T): T? = order.withLock {
        withContext(Dispatchers.IO) {
            try {
                use()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                // Never logged: a message could quote the text.
                null
            }
        }
    }
}
