package tech.intrador.tailterm

import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow

internal class InMemoryExtraKeysStore : ExtraKeysStore {
    private val stored = MutableStateFlow(ExtraKeysLayout.Default)

    override val layout: Flow<ExtraKeysLayout> = stored

    override suspend fun save(layout: ExtraKeysLayout) {
        stored.value = layout
    }
}
