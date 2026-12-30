package tech.intrador.tailterm.session

import java.net.InetAddress
import java.util.Collections
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.connectbot.sshlib.transport.KtorTcpTransportFactory
import org.connectbot.sshlib.transport.Transport
import org.connectbot.sshlib.transport.TransportException

/**
 * Turns a Machine's address (a MagicDNS name or an IP literal) into IP addresses. The Session
 * connector asks it once per connection and connects only to tailnet addresses among the answers.
 */
fun interface MachineAddressResolver {
    /** The addresses [address] resolves to; empty, or an exception, when it resolves to none. */
    suspend fun resolve(address: String): List<InetAddress>

    companion object {
        /** The platform resolver; MagicDNS answers through it while the Tailscale VPN is on. */
        val System = MachineAddressResolver { address ->
            withContext(Dispatchers.IO) { InetAddress.getAllByName(address).toList() }
        }
    }
}

/**
 * Opens one TCP connection, which SSH then runs over, to [InetAddress] itself; tests redirect it
 * to a fake server. Throws when the connection fails.
 */
internal fun interface Dial {
    suspend fun connect(address: InetAddress, port: Int): Transport

    companion object {
        /** A literal address, which sshlib parses without asking DNS again. */
        val Direct = Dial { address, port -> KtorTcpTransportFactory(address.hostAddress, port).create() }
    }
}

/**
 * How long a connection attempt runs alone before the next address is tried beside it, as in
 * Happy Eyeballs (RFC 8305, section 5); a failed attempt starts the next one at once.
 */
private val CONNECTION_ATTEMPT_DELAY = 250.milliseconds

/**
 * The first TCP connection to one of [addresses] that succeeds, tried in their order: the next
 * address is tried when an attempt fails or has not connected within [attemptDelay], and the
 * attempts still running are dropped once one connects. Only TCP connections are raced, so a
 * Machine that answers on one address is never asked again on another, whatever SSH says next.
 * Throws [TransportException] when every attempt fails; the caller bounds the total time.
 */
@OptIn(ExperimentalCoroutinesApi::class)
internal suspend fun Dial.connectFirst(
    addresses: List<InetAddress>,
    port: Int,
    attemptDelay: Duration = CONNECTION_ATTEMPT_DELAY,
): Transport {
    require(addresses.isNotEmpty()) { "No address to connect to" }
    val winner = CompletableDeferred<Transport>()
    val failures = Collections.synchronizedList(mutableListOf<String>())
    try {
        coroutineScope {
            val failed = Channel<Unit>(Channel.UNLIMITED)
            val attempts = launch {
                addresses.forEachIndexed { index, address ->
                    if (index > 0) withTimeoutOrNull(attemptDelay) { failed.receive() }
                    launch {
                        try {
                            val transport = connect(address, port)
                            if (!winner.complete(transport)) withContext(NonCancellable) { transport.close() }
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            failures += "${address.hostAddress}: ${e.message}"
                            failed.trySend(Unit)
                        }
                    }
                }
            }
            select {
                winner.onAwait { }
                attempts.onJoin { }
            }
            attempts.cancel()
        }
    } catch (e: CancellationException) {
        if (winner.isCompleted) withContext(NonCancellable) { ignoringFailure { winner.getCompleted().close() } }
        throw e
    }
    if (winner.isCompleted) return winner.getCompleted()
    throw TransportException("No tailnet address connected on port $port: ${failures.joinToString("; ")}", null)
}
