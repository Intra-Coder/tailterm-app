package tech.intrador.tailterm

/** What the list can say about a Machine being on the tailnet. */
enum class MachineStatus {
    ONLINE,
    OFFLINE,

    /** No Seed reports a manual Machine, so nothing is known about it. */
    UNKNOWN,
}

val Machine.status: MachineStatus
    get() = when {
        manual -> MachineStatus.UNKNOWN
        online -> MachineStatus.ONLINE
        else -> MachineStatus.OFFLINE
    }

/** The Machine's tailnet address as the owner reads it: its first tailnet IP, else what a Session dials. */
val Machine.shownAddress: String
    get() = tailnetAddresses.firstOrNull() ?: address

/** The address under the Machine's name in its row; null when it would only repeat the name. */
val Machine.rowAddress: String?
    get() = shownAddress.takeIf { it != name }

/**
 * Whether saving [this] or [other] stores the same options. A blank Login user is the default one,
 * and the spaces around a typed one are not kept.
 */
fun MachineOptions.sameChoiceAs(other: MachineOptions): Boolean =
    autoTmux == other.autoTmux &&
        loginUserOverride.orEmpty().trim() == other.loginUserOverride.orEmpty().trim()
