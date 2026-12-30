package tech.intrador.tailterm.files

import java.time.Instant
import java.util.concurrent.ConcurrentHashMap
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/**
 * Text typed in the editor and not saved yet. [version] and [format] are those of the file it was
 * typed over, so saving it over a file changed since is a conflict.
 */
class EditorDraft(val text: String, val version: FileVersion, val format: TextFormat)

/**
 * The unsaved drafts the phone keeps until the owner saves or discards them (ADR 0003), by
 * `Machine.name` and the file's absolute path. They hold the content of the owner's files: an
 * implementation keeps them in the app's private storage, out of backups and out of logs.
 */
interface EditorDraftStore {
    suspend fun load(machine: String, path: String): EditorDraft?
    suspend fun save(machine: String, path: String, draft: EditorDraft)
    suspend fun remove(machine: String, path: String)

    /** Forgets every draft of the Machine named [machine]. */
    suspend fun removeAll(machine: String)
}

/** An [EditorDraftStore] that forgets everything when the process ends; for tests and as a default. */
class InMemoryEditorDraftStore : EditorDraftStore {
    private val drafts = ConcurrentHashMap<Pair<String, String>, EditorDraft>()

    override suspend fun load(machine: String, path: String): EditorDraft? = drafts[machine to path]

    override suspend fun save(machine: String, path: String, draft: EditorDraft) {
        drafts[machine to path] = draft
    }

    override suspend fun remove(machine: String, path: String) {
        drafts.remove(machine to path)
    }

    override suspend fun removeAll(machine: String) {
        drafts.keys.removeAll { it.first == machine }
    }
}

/** An [EditorDraft] as the phone's storage holds it. */
object EditorDraftJson {
    @Serializable
    private class Stored(
        val text: String,
        val size: Long,
        /** Whole seconds, as SFTP reports them. */
        val modifiedAt: Long?,
        val sha256: String,
        val lineBreak: LineBreak,
        val finalNewline: Boolean,
    )

    private val json = Json { ignoreUnknownKeys = true }

    fun encode(draft: EditorDraft): String = json.encodeToString(
        Stored(
            text = draft.text,
            size = draft.version.size,
            modifiedAt = draft.version.modifiedAt?.epochSecond,
            sha256 = draft.version.sha256,
            lineBreak = draft.format.lineBreak,
            finalNewline = draft.format.finalNewline,
        ),
    )

    /** Throws [IllegalArgumentException] when [payload] is not a draft. */
    fun decode(payload: String): EditorDraft {
        val stored = json.decodeFromString<Stored>(payload)
        return EditorDraft(
            text = stored.text,
            version = FileVersion(stored.size, stored.modifiedAt?.let(Instant::ofEpochSecond), stored.sha256),
            format = TextFormat(stored.lineBreak, stored.finalNewline),
        )
    }
}
