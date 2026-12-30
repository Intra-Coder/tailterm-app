package tech.intrador.tailterm.session

import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import tech.intrador.tailterm.HostKeyChangedException
import tech.intrador.tailterm.HostKeyStore
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.MachineDirectory
import tech.intrador.tailterm.MachineRecords
import tech.intrador.tailterm.SeedVpnOff
import tech.intrador.tailterm.SeedQuery

/**
 * Opens Sessions over Tailscale SSH. Commands ([runCommand]) and any other channel ([logIn]) take
 * the same login as a Session, described below.
 *
 * Authentication is SSH `none` only: the tailnet identity is the credential. If the Machine
 * refuses it, the Session closes with [CloseReason.LoginRefused] without trying any other method.
 *
 * Every host key the Machine presents, re-exchanges included, is checked before any login. A
 * Machine is pinned to the keys Tailscale publishes for it ([Machine.hostKeys]), otherwise to the
 * keys remembered in [hostKeys]; a key matching none ends the Session with
 * [CloseReason.HostKeyMismatch] and no prompt. Only a Machine with no pins, in practice a manual
 * Machine on first use, asks the owner ([SessionEvent.HostKeyReceived]); the key the owner
 * confirms is remembered in [hostKeys], and a declined one is not.
 *
 * @param port SSH port on the Machine; Tailscale SSH listens on 22.
 * @param handshakeTimeout Limit for reaching the Machine and receiving its host key. The time the
 *   owner takes to answer [SessionEvent.HostKeyReceived] does not count.
 * @param commandTimeout Limit for the whole of [runCommand], output included.
 * @param approvalTimeout Limit for the login, including the wait for an Approval after
 *   [SessionEvent.ApprovalRequired]; past it the Session closes with [CloseReason.ApprovalExpired].
 * @param hostKeys Remembered host keys, keyed by Machine name; share it with the Machine directory.
 * @param records Keeps a key from being remembered for a Machine removed meanwhile; share it with the
 *   Machine directory.
 * @param routeObservation Whether the app has a tailnet route to the Machine now.
 * @param resolver Resolves the Machine's address, once per connection. Only tailnet addresses
 *   (100.64.0.0/10 or fd7a:115c:a1e0::/48) among the answers are connected to, by address, so DNS
 *   is not asked again; with none the attempt ends before any SSH handshake, as
 *   [CloseReason.VpnOff] without a tailnet route, otherwise [CloseReason.OutsideTailnet]. When a
 *   TCP connection to one fails or is slow, the next is tried, within [handshakeTimeout]; once a
 *   TCP connection is open, a host-key mismatch, refused login or Approval outcome is final.
 */
class SshSessionConnector internal constructor(
    private val port: Int = 22,
    private val handshakeTimeout: Duration = 30.seconds,
    private val commandTimeout: Duration = 30.seconds,
    private val approvalTimeout: Duration = DEFAULT_APPROVAL_TIMEOUT,
    private val dispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val hostKeys: HostKeyStore = InMemoryHostKeyStore(),
    private val routeObservation: (Machine) -> VpnRoute = { VpnRoute.Unknown },
    private val resolver: MachineAddressResolver = MachineAddressResolver.System,
    /** How a TCP connection to one tailnet address is opened; tests reach their fake server through it. */
    private val dial: Dial,
    private val records: MachineRecords = MachineRecords(),
) : SessionConnector {
    constructor(
        port: Int = 22,
        handshakeTimeout: Duration = 30.seconds,
        commandTimeout: Duration = 30.seconds,
        approvalTimeout: Duration = DEFAULT_APPROVAL_TIMEOUT,
        dispatcher: CoroutineDispatcher = Dispatchers.IO,
        hostKeys: HostKeyStore = InMemoryHostKeyStore(),
        routeObservation: (Machine) -> VpnRoute = { VpnRoute.Unknown },
        resolver: MachineAddressResolver = MachineAddressResolver.System,
        records: MachineRecords = MachineRecords(),
    ) : this(
        port, handshakeTimeout, commandTimeout, approvalTimeout, dispatcher, hostKeys, routeObservation, resolver, Dial.Direct, records,
    )

    override fun open(machine: Machine): Session = SshTerminalSession(target(machine), dispatcher).also { it.start() }

    /**
     * Logs in to [machine] the way [open] does, without opening any channel: the result holds the
     * logged-in connection, on which the caller opens a command or the SFTP subsystem and which
     * it closes, or the [CloseReason] a Session would close with.
     *
     * A Machine with no pins is handled as [firstContact] says; [onHostKeyMismatch] and
     * [onApprovalRequired] get what a Session reports as [SessionEvent.HostKeyMismatch] and
     * [SessionEvent.ApprovalRequired].
     */
    internal suspend fun logIn(
        machine: Machine,
        firstContact: FirstContact,
        onHostKeyMismatch: (HostKey) -> Unit = {},
        onApprovalRequired: (String) -> Unit = {},
    ): LoginResult {
        var result: LoginResult? = null
        try {
            withContext(dispatcher) { result = target(machine).logIn(firstContact, onHostKeyMismatch, onApprovalRequired) }
        } catch (e: CancellationException) {
            // Cancelled as the login completed: nobody will close the connection but us.
            (result as? LoginResult.LoggedIn)?.login?.close()
            throw e
        }
        return checkNotNull(result)
    }

    /**
     * Runs [command] on [machine] without a terminal and returns its standard output.
     *
     * Same credential-free login and pinning as [open], but the owner is never asked: a Machine
     * with no pins is trusted on first contact and its key remembered in [hostKeys]. It serves
     * Seed queries (ADR 0001).
     */
    suspend fun runCommand(machine: Machine, command: String): CommandResult =
        withContext(dispatcher) { runSshCommand(target(machine), command) }

    /** [machine] with this connector's port, limits, pins and resolver; an attempt that never reached it is VpnOff without a route. */
    private fun target(machine: Machine) = SshTarget(
        machine, port, handshakeTimeout, commandTimeout, approvalTimeout,
        records.hostKeysFor(machine, hostKeys), resolver, dial,
        vpnRoute = { routeObservation(machine) },
    )

    /**
     * Asks a Seed for [MachineDirectory.STATUS_COMMAND] with [runCommand]; throws
     * [HostKeyChangedException] when the Seed's host key matches none pinned for it.
     */
    val seedQuery: SeedQuery = SeedQuery { seed ->
        when (val result = runCommand(seed, MachineDirectory.STATUS_COMMAND)) {
            is CommandResult.Completed -> result.output.takeIf { result.exitStatus == 0L }
            is CommandResult.Refused -> null
            is CommandResult.Failed -> when (result.reason) {
                is CloseReason.HostKeyMismatch -> throw HostKeyChangedException(seed.name)
                CloseReason.VpnOff -> throw SeedVpnOff()
                // Includes OutsideTailnet: nothing was sent to the address the name resolved to.
                else -> null
            }
        }
    }

    companion object {
        /**
         * Tailscale SSH holds a check-mode login for up to 30 minutes per Approval check, within a
         * 35-minute login grace; the Session waits slightly longer so Tailscale decides first.
         */
        val DEFAULT_APPROVAL_TIMEOUT: Duration = 36.minutes
    }
}
