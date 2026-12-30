package tech.intrador.tailterm.files

import java.io.File
import kotlinx.coroutines.Deferred
import tech.intrador.tailterm.MachineRecords

/**
 * What every file browser visit takes from the app: the [connector] that opens Remote files, the
 * one private [downloadCache] folder, and [downloadCacheReady], which completes once the cache left
 * by a previous run has been emptied. Downloads wait for it. [drafts] keeps the editor's unsaved text,
 * and [records] keeps a visit from storing any for a Machine removed meanwhile.
 */
class FileBrowserServices(
    val connector: RemoteFilesConnector,
    val downloadCache: File,
    val downloadCacheReady: Deferred<Unit>,
    val drafts: EditorDraftStore,
    val records: MachineRecords,
)
