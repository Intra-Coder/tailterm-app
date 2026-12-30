package tech.intrador.tailterm.session

import java.net.InetAddress
import kotlin.time.Duration
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.connectbot.sshlib.ConnectResult
import org.connectbot.sshlib.HostKeyVerifier
import org.connectbot.sshlib.PublicKey
import org.connectbot.sshlib.SshClient
import org.connectbot.sshlib.SshClientConfig
import org.connectbot.sshlib.transport.TransportFactory
import tech.intrador.tailterm.HostKeyStore
import tech.intrador.tailterm.Machine

/**
 * A Machine as every SSH connection to it is made: the tailnet addresses its name resolves to and
 * [port], the time limits, the host keys that pin it, and how a failure to reach it is told apart
 * from a missing VPN route. Host keys stay keyed by the Machine's name, never by its address.
 *
 * @param handshakeTimeout Limit for resolving and reaching the Machine and receiving its host key.
 * @param commandTimeout Limit for a whole command without a terminal, output included.
 * @param approvalTimeout Limit for the login, the wait for an Approval included.
 * @param hostKeys Remembered host keys, keyed by Machine name.
 * @param resolver Resolves the Machine's address; asked once, by [resolve].
 * @param dial Opens a TCP connection to one of the addresses [resolve] kept.
 * @param vpnRoute Whether the app has a tailnet route to the Machine now.
 */
internal class SshTarget(
    val machine: Machine,
    val port: Int,
    val handshakeTimeout: Duration,
    val commandTimeout: Duration,
    val approvalTimeout: Duration,
    val hostKeys: HostKeyStore,
    private val resolver: MachineAddressResolver,
    private val dial: Dial,
    private val vpnRoute: () -> VpnRoute,
) {
    /** The tailnet addresses every connection of this target tries, in order; set by [resolve]. */
    @Volatile
    private var addresses: List<InetAddress> = emptyList()

    /**
     * Resolves the Machine's address, once, and keeps the tailnet addresses among the answers,
     * in their order, for every later connection. Null when there is one; otherwise why the attempt ends
     * here, before anything is sent: [CloseReason.VpnOff] without a tailnet route, else
     * [CloseReason.OutsideTailnet] for a name that resolves only elsewhere, or
     * [CloseReason.Unreachable] for one that does not resolve within [handshakeTimeout].
     */
    suspend fun resolve(): CloseReason? {
        val resolved = try {
            withTimeoutOrNull(handshakeTimeout) { resolver.resolve(machine.address) }.orEmpty()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            emptyList()
        }
        addresses = resolved.filter(::inTailnet).distinct()
        return when {
            addresses.isNotEmpty() -> null
            resolved.isEmpty() -> unreachable("${machine.address} not resolved", reached = false)
            vpnRoute() == VpnRoute.Absent -> CloseReason.VpnOff
            else -> CloseReason.OutsideTailnet
        }
    }

    /** The keys the Machine must present; null when it has none yet. */
    suspend fun pins(): List<PinnedKey>? = hostKeys.pinsFor(machine)

    /**
     * A client for the Machine at the first address [resolve] kept that accepts a TCP connection
     * (see [connectFirst]), which checks its host keys with [verifier] and offers pinned key types
     * first. [handshakeTimeout] bounds the key exchange unless [configure] says otherwise.
     */
    suspend fun client(verifier: HostKeyVerifier, configure: SshClientConfig.Builder.() -> Unit = {}): SshClient {
        val candidates = addresses.ifEmpty { error("resolve() first") }
        val transport = TransportFactory { dial.connectFirst(candidates, port) }
        val pins = pins()
        return SshClient(
            SshClientConfig {
                transportFactory = transport
                hostKeyVerifier = verifier
                hostKeyAlgorithms = preferPinnedAlgorithms(hostKeyAlgorithms, pins)
                handshakeTimeoutMs = handshakeTimeout.inWholeMilliseconds
                configure()
            },
        )
    }

    /**
     * Why [result] opens no Session, or null when it succeeded. [mismatch] is the key a pinned
     * verifier refused; [reached] tells whether the Machine already presented a host key, after
     * which a broken transport is the Machine's failure, not a missing VPN route.
     */
    fun failure(result: ConnectResult, mismatch: HostKey?, reached: Boolean): CloseReason? = when (result) {
        is ConnectResult.Success -> null
        is ConnectResult.HostKeyRejected -> mismatch?.let(CloseReason::HostKeyMismatch) ?: CloseReason.HostKeyDeclined
        is ConnectResult.TransportError -> unreachable(result.cause.message, reached)
        is ConnectResult.AlgorithmMismatch -> CloseReason.Unreachable(result.message)
        is ConnectResult.ProtocolError -> CloseReason.Unreachable(result.message)
    }

    /** Why the Machine could not be reached; see [failure] for [reached]. */
    fun unreachable(detail: String?, reached: Boolean): CloseReason = when {
        reached -> CloseReason.Unreachable(detail)
        vpnRoute() == VpnRoute.Absent -> CloseReason.VpnOff
        else -> CloseReason.Unreachable(detail)
    }

    /**
     * The host key the Machine presents now, read on a connection that refuses it, so nothing is
     * ever sent after the key exchange. Null when no key arrives within [handshakeTimeout].
     */
    suspend fun presentedHostKey(): PublicKey? {
        var presented: PublicKey? = null
        val client = client(
            object : HostKeyVerifier {
                override suspend fun verify(key: PublicKey): Boolean {
                    presented = key
                    return false
                }
            },
        )
        try {
            withTimeoutOrNull(handshakeTimeout) { client.connect() }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // No key this time.
        } finally {
            withContext(NonCancellable) { ignoringFailure { client.disconnect() } }
        }
        return presented
    }
}
