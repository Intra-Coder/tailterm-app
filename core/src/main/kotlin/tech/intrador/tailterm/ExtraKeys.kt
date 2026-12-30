package tech.intrador.tailterm

import kotlinx.coroutines.flow.Flow

/**
 * One choice in the extra keys under the terminal. The four arrows are one choice, [Arrows]: they
 * are shown, hidden and moved together. The declaration order is the default row,
 * [ExtraKeysLayout.Default]; Paste comes early so that it is on screen without swiping the row.
 * The names are stored on the phone: renaming one drops it from every saved layout.
 */
enum class ExtraKey(internal val kind: Kind) {
    Escape(Kind.Control),
    Paste(Kind.Paste),
    Ctrl(Kind.Control),
    Alt(Kind.Control),
    Tab(Kind.Control),
    Arrows(Kind.Arrows),
    Pipe(Kind.Symbol),
    Slash(Kind.Symbol),
    Dash(Kind.Symbol),
    Tilde(Kind.Symbol),
    Home(Kind.Navigation),
    End(Kind.Navigation),
    PageUp(Kind.Navigation),
    PageDown(Kind.Navigation),
    ;

    /** Keys of one kind that stand next to each other in the row form one tight group. */
    internal enum class Kind { Control, Arrows, Symbol, Navigation, Paste }
}

/** One key in the owner's order, and whether the row shows it. */
data class ExtraKeyChoice(val key: ExtraKey, val shown: Boolean)

/**
 * The owner's extra keys: every [ExtraKey] exactly once, in their order, with at least one shown.
 * Every change returns a new layout that keeps both rules; a change that would break one (hiding
 * the last shown key, moving past an end) returns this layout unchanged.
 */
class ExtraKeysLayout private constructor(val keys: List<ExtraKeyChoice>) {
    init {
        require(keys.map { it.key }.sorted() == ExtraKey.entries) { "every extra key exactly once: $keys" }
        require(keys.any { it.shown }) { "at least one extra key shown" }
    }

    /** The keys the row shows, in order. */
    val shown: List<ExtraKey> get() = keys.filter { it.shown }.map { it.key }

    /**
     * The row's groups: neighbouring shown keys of one kind (Ctrl, Alt and Tab; the symbols)
     * stay together, and any other neighbour starts a new group. Hidden keys don't split a group.
     */
    val rowGroups: List<List<ExtraKey>>
        get() = shown.fold(mutableListOf<MutableList<ExtraKey>>()) { groups, key ->
            val last = groups.lastOrNull()
            if (last != null && last.last().kind == key.kind) last += key else groups += mutableListOf(key)
            groups
        }

    val isDefault: Boolean get() = this == Default

    fun isShown(key: ExtraKey): Boolean = keys.first { it.key == key }.shown

    /** Whether [key] is shown and hiding it would still leave another key shown. */
    fun canHide(key: ExtraKey): Boolean = isShown(key) && keys.count { it.shown } > 1

    /** Shows a hidden [key], or hides a shown one unless it is the last shown. */
    fun toggled(key: ExtraKey): ExtraKeysLayout {
        if (isShown(key) && !canHide(key)) return this
        return ExtraKeysLayout(keys.map { if (it.key == key) it.copy(shown = !it.shown) else it })
    }

    /** Moves [key] to [index] in the order; an index outside the list leaves the layout as is. */
    fun moved(key: ExtraKey, index: Int): ExtraKeysLayout {
        val from = keys.indexOfFirst { it.key == key }
        if (index !in keys.indices || index == from) return this
        return ExtraKeysLayout(keys.toMutableList().apply { add(index, removeAt(from)) })
    }

    /** Every key in the default order: "Restaurar padrão". */
    fun restored(): ExtraKeysLayout = Default

    /** The stored form: `+Name` for a shown key and `-Name` for a hidden one, in order. */
    fun encode(): String = keys.joinToString(",") { (if (it.shown) "+" else "-") + it.key.name }

    override fun equals(other: Any?): Boolean = other is ExtraKeysLayout && other.keys == keys
    override fun hashCode(): Int = keys.hashCode()
    override fun toString(): String = "ExtraKeysLayout(${encode()})"

    companion object {
        val Default = ExtraKeysLayout(ExtraKey.entries.map { ExtraKeyChoice(it, shown = true) })

        /**
         * Reads [encode]'s form back. Unknown names and repeats are dropped, and a key the stored
         * list lacks joins at the end, hidden: the app gained it after the owner saved their row,
         * which stays as they left it. Nothing readable, or nothing shown, gives [Default].
         */
        fun decode(stored: String?): ExtraKeysLayout {
            if (stored.isNullOrEmpty()) return Default
            val read = linkedMapOf<ExtraKey, Boolean>()
            for (entry in stored.split(',')) {
                val shown = when (entry.firstOrNull()) {
                    '+' -> true
                    '-' -> false
                    else -> continue
                }
                val key = ExtraKey.entries.firstOrNull { it.name == entry.substring(1) } ?: continue
                read.putIfAbsent(key, shown)
            }
            if (read.isEmpty()) return Default
            if (read.values.none { it }) return Default
            for (key in ExtraKey.entries) read.putIfAbsent(key, false)
            return ExtraKeysLayout(read.map { (key, shown) -> ExtraKeyChoice(key, shown) })
        }
    }
}

/** The owner's extra keys on this phone, shared by every Session; [layout] follows each save. */
interface ExtraKeysStore {
    val layout: Flow<ExtraKeysLayout>
    suspend fun save(layout: ExtraKeysLayout)
}
