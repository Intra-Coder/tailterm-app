package tech.intrador.tailterm.session

import java.net.ConnectException
import java.net.InetAddress
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.awaitCancellation
import org.connectbot.sshlib.transport.KtorTcpTransportFactory

/**
 * The tailnet as connector tests see it: [resolver] answers for Machine names, and every
 * connection to a tailnet address reaches the fake server listening on loopback at the same port.
 * [dialed] records each address a connection was opened to, [lookups] each name resolved.
 *
 * @param refusing Addresses whose TCP connection is refused at once.
 * @param silent Addresses whose TCP connection never completes, as when packets are dropped.
 * @param answer The addresses a name resolves to; by default every name is the tailnet node
 *   [NODE].
 */
internal class FakeTailnet(
    private val refusing: Set<InetAddress> = emptySet(),
    private val silent: Set<InetAddress> = emptySet(),
    private val answer: (String) -> List<InetAddress> = { listOf(NODE) },
) {
    val lookups: MutableList<String> = CopyOnWriteArrayList()
    val dialed: MutableList<InetAddress> = CopyOnWriteArrayList()

    val resolver = MachineAddressResolver { name ->
        lookups += name
        answer(name)
    }

    val dial = Dial { address, port ->
        dialed += address
        when (address) {
            in refusing -> throw ConnectException("Connection refused: ${address.hostAddress}")
            in silent -> awaitCancellation()
            else -> KtorTcpTransportFactory("127.0.0.1", port).create()
        }
    }

    companion object {
        /** A tailnet IPv4 address; connections to it reach the fake server. */
        val NODE: InetAddress = InetAddress.getByName("100.64.0.1")

        /** Every name resolves to [NODE]. */
        val default = FakeTailnet()
    }
}
