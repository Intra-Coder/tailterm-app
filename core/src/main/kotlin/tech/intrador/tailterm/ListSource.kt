package tech.intrador.tailterm

import java.text.Normalizer
import java.util.Locale

/** The Seed named [seed] answered with the Machine list at [updatedAt], in epoch milliseconds. */
data class ListSource(val seed: String, val updatedAt: Long)

/**
 * Machines together with the [source] they came from, read and published as one value so rows
 * and provenance never come from different moments. [source] is null when no Seed has answered,
 * or for a cache written before sources were kept.
 *
 * [recent] holds the listed Machines the owner opened most recently in a Session, newest first,
 * up to [MachineDirectory.RECENT_LIMIT]: the same instances as in [machines], so a recent
 * Machine carries its current options, and a Machine no longer listed is not recent.
 */
data class MachineList(
    val machines: List<Machine>,
    val source: ListSource? = null,
    val recent: List<Machine> = emptyList(),
) {
    /**
     * The Machines whose name contains [query], ignoring case, accents and the spaces around
     * [query], in list order; every Machine for a blank [query].
     */
    fun matching(query: String): List<Machine> {
        val wanted = query.trim().folded()
        if (wanted.isEmpty()) return machines
        return machines.filter { wanted in it.name.folded() }
    }

    companion object {
        val EMPTY = MachineList(emptyList())
    }
}

/** [this] without combining marks and in lower case, so "Pátio" and "PATIO" compare equal. */
private fun String.folded(): String =
    COMBINING_MARKS.replace(Normalizer.normalize(this, Normalizer.Form.NFD), "").lowercase(Locale.ROOT)

private val COMBINING_MARKS = Regex("\\p{Mn}+")
