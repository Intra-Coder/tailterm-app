package tech.intrador.tailterm.storage

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.core.handlers.ReplaceFileCorruptionHandler
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.stringPreferencesKey
import java.io.File
import kotlinx.coroutines.flow.first
import tech.intrador.tailterm.files.EditorDraft
import tech.intrador.tailterm.files.EditorDraftJson
import tech.intrador.tailterm.files.EditorDraftStore

/**
 * Unsaved editor drafts in their own DataStore file, one entry per Machine name and file path.
 * The one store that holds the content of the owner's files (ADR 0003): it lives in the app's
 * private no-backup folder, which neither a backup nor a transfer to another phone copies, and
 * nothing here is logged. A file that cannot be read any more holds no draft to recover, so it
 * starts again empty instead of refusing every later draft. Create one per process.
 */
class DataStoreEditorDraftStore(context: Context) : EditorDraftStore {
    private val dataStore: DataStore<Preferences> = PreferenceDataStoreFactory.create(
        corruptionHandler = ReplaceFileCorruptionHandler { emptyPreferences() },
        produceFile = { File(context.applicationContext.noBackupFilesDir, "editor_drafts.preferences_pb") },
    )

    override suspend fun load(machine: String, path: String): EditorDraft? =
        dataStore.data.first()[entry(machine, path)]?.let(EditorDraftJson::decode)

    override suspend fun save(machine: String, path: String, draft: EditorDraft) {
        val stored = EditorDraftJson.encode(draft)
        dataStore.edit { it[entry(machine, path)] = stored }
    }

    override suspend fun remove(machine: String, path: String) {
        dataStore.edit { it.remove(entry(machine, path)) }
    }

    override suspend fun removeAll(machine: String) {
        dataStore.edit { preferences ->
            preferences.asMap().keys.filter { it.name.startsWith("$machine/") }.forEach { preferences.remove(it) }
        }
    }

    /** A Machine name holds no slash and the path starts with one, so the two never run together. */
    private fun entry(machine: String, path: String): Preferences.Key<String> {
        require(path.startsWith("/")) { "a draft is kept by absolute path" }
        return stringPreferencesKey(machine + path)
    }
}
