package tech.intrador.tailterm.remoteinput

/** The TCP port of a remote screen attempt: 5900 unless the owner overrides it. */
object RemotePort {
    const val DEFAULT: Int = 5900
    private const val MIN: Int = 1
    private const val MAX: Int = 65535

    /** Parses the owner's port text; null when it is not a decimal port in 1..65535. */
    fun parse(text: String): Int? {
        val trimmed = text.trim()
        if (trimmed.isEmpty() || trimmed.any { it !in '0'..'9' }) return null
        val port = trimmed.toIntOrNull() ?: return null
        return port.takeIf(::isValid)
    }

    /** True when [port] is a valid TCP port. */
    fun isValid(port: Int): Boolean = port in MIN..MAX
}
