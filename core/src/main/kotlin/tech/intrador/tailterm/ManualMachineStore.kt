package tech.intrador.tailterm

import java.util.Locale

/**
 * The Machines the owner added by hand, as their names in the order added. Names only: public
 * data, nothing secret.
 */
interface ManualMachineStore {
    suspend fun load(): List<String>
    suspend fun save(machines: List<String>)
}

/** A [ManualMachineStore] that forgets everything when the process ends; for tests and as a default. */
class InMemoryManualMachineStore : ManualMachineStore {
    @Volatile
    private var machines: List<String> = emptyList()

    override suspend fun load(): List<String> = machines

    override suspend fun save(machines: List<String>) {
        this.machines = machines.toList()
    }
}

/**
 * The name a manual Machine typed as [entry] is known by: trimmed, lower case, without a trailing
 * dot. Null unless it is a MagicDNS short name, a full `.ts.net` name, or a tailnet IPv4 address
 * (100.64.0.0/10); anything else could reach a host outside the tailnet.
 */
internal fun manualMachineName(entry: String): String? {
    val name = entry.trim().lowercase(Locale.ROOT).removeSuffix(".")
    return name.takeIf { isTailnetAddress(it) || isTailnetName(it) }
}

private fun isTailnetAddress(text: String): Boolean {
    val octets = text.split('.')
    if (octets.size != 4 || octets.any { !OCTET.matches(it) }) return false
    val values = octets.map(String::toInt)
    return values[0] == 100 && values[1] in 64..127 && values.all { it in 0..255 }
}

private fun isTailnetName(text: String): Boolean {
    val labels = text.split('.')
    if (labels.any { !LABEL.matches(it) } || labels.first().all(Char::isDigit)) return false
    return labels.size == 1 || text.endsWith(".ts.net")
}

private val OCTET = Regex("0|[1-9][0-9]{0,2}")
private val LABEL = Regex("[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?")
