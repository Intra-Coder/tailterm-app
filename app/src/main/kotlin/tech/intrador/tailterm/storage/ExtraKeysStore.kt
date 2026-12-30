package tech.intrador.tailterm.storage

import android.content.Context
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import tech.intrador.tailterm.ExtraKeysLayout
import tech.intrador.tailterm.ExtraKeysStore
import java.io.IOException

private val Context.extraKeysPreferences by preferencesDataStore(name = "extra_keys")
private val extraKeysLayout = stringPreferencesKey("layout")

/**
 * The owner's extra keys in their own DataStore file. Nothing stored means today's row, and so
 * does a file that can't be read: the terminal keeps its keys either way.
 */
internal class AndroidExtraKeysStore(context: Context) : ExtraKeysStore {
    private val preferences = context.applicationContext.extraKeysPreferences

    override val layout: Flow<ExtraKeysLayout> = preferences.data
        .map { ExtraKeysLayout.decode(it[extraKeysLayout]) }
        .catch { if (it is IOException) emit(ExtraKeysLayout.Default) else throw it }
        .distinctUntilChanged()

    override suspend fun save(layout: ExtraKeysLayout) {
        preferences.edit { it[extraKeysLayout] = layout.encode() }
    }
}
