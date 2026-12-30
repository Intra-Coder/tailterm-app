import java.nio.file.Files
import java.nio.file.Path
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.time.Duration.Companion.milliseconds
import tech.intrador.tailterm.fakessh.*

private const val first = "https://login.tailscale.com/a/first"
private const val second = "https://login.tailscale.com/a/second"

// Only stdin can drive the fixture. The SSH port itself is on 127.0.0.1.
fun main(args: Array<String>) {
    val root = Files.createDirectory(Path.of(args.single(), "sftp"))
    Files.write(root.resolve("sample"), ByteArray(65536) { it.toByte() })
    while (readlnOrNull() == "new") {
        val reading = LinkedBlockingQueue<Long>()
        val alternate = FakeTailscaleSshServer.generateHostKey()
        FakeTailscaleSshServer(
            checkModeBanners = mapOf("held" to "Visit <$first> to approve."),
            commandOutputs = mapOf("probe" to "ok"),
            refuseExec = { it != "probe" },
            sftpRoot = root,
            sftpReadLimit = 1024,
            sftpReadDelay = { offset ->
                if (offset == 7L) {
                    reading.add(offset)
                    10000.milliseconds
                } else 0.milliseconds
            },
            sftpLink = SftpLink(roundTrip = 12.milliseconds),
        ).use { fake ->
            println("${fake.port} ${fake.hostKeyLine} ${FakeTailscaleSshServer.hostKeyLine(alternate)}")
            val held by lazy { fake.awaitHeldLogin() }
            val shell by lazy { fake.awaitShell() }
            while (true) {
                val cmd = readlnOrNull() ?: return
                if (cmd == "end") break
                val result: Any = when (cmd) {
                    "auth" -> fake.authAttempts.joinToString(",") { "${it.user}/${it.method}" }
                    "rotate" -> { fake.changeHostKey(alternate); fake.rekey() }
                    "rekey" -> fake.rekey()
                    "second" -> held.sendBanner("Visit $second")
                    "grant" -> held.grant()
                    "deny" -> held.deny()
                    "refuse" -> held.refuse("Access denied. Ask again at $second")
                    "drop" -> held.drop()
                    "gone" -> { held.awaitClientGone(); check(fake.noShellStarted()) }
                    "pty" -> "${shell.terminalType} ${shell.environment["COLORTERM"]} ${shell.ptySizes.first()}"
                    "resize" -> shell.awaitPtySize(PtySize(111, 42))
                    "exit" -> { shell.send("last"); shell.sendError("final error"); shell.exit(0) }
                    "break" -> shell.dropConnection()
                    "reading" -> checkNotNull(reading.poll(5, TimeUnit.SECONDS))
                    "channels" -> fake.sftpConnections.single() == fake.execRequests.single().connection
                    else -> error(cmd)
                }
                println(if (result == Unit) "ok" else result)
            }
        }
        println("ok")
    }
}
