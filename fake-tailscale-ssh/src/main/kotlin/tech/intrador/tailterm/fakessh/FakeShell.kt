package tech.intrador.tailterm.fakessh

import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import org.apache.sshd.server.Environment
import org.apache.sshd.server.ExitCallback
import org.apache.sshd.server.Signal
import org.apache.sshd.server.channel.ChannelSession
import org.apache.sshd.server.command.Command

/** A PTY size as the server sees it. */
data class PtySize(val columns: Int, val rows: Int)

/**
 * Scripted remote process behind one shell or exec request.
 *
 * It echoes every input byte back to stdout and records the input, the terminal type, the PTY
 * size at start and every window-size change. Tests drive it with [send], [exit] and
 * [dropConnection].
 */
class FakeShell internal constructor(
    /** The exec command, or null for an interactive shell request. */
    val command: String?,
    private val onStart: (FakeShell) -> Unit,
) : Command {
    private lateinit var stdin: InputStream
    private lateinit var stdout: OutputStream
    private lateinit var stderr: OutputStream
    private lateinit var exitCallback: ExitCallback
    private lateinit var channel: ChannelSession
    private val input = ByteArrayOutputStream()
    private val sizes = CopyOnWriteArrayList<PtySize>()

    @Volatile
    var terminalType: String? = null
        private set

    /** Environment variables the client set before the shell started, plus PTY variables. */
    @Volatile
    var environment: Map<String, String> = emptyMap()
        private set

    /** The PTY size at start followed by every window-size change, in order. */
    val ptySizes: List<PtySize> get() = sizes.toList()

    /** Every byte received on stdin so far. */
    fun receivedInput(): ByteArray = synchronized(input) { input.toByteArray() }

    /** Waits until the received input, decoded as UTF-8, contains [text]. */
    fun awaitInput(text: String, timeout: Duration = 5.seconds) {
        awaitCondition(timeout, { "Input ${String(receivedInput())} never contained $text" }) {
            String(receivedInput(), Charsets.UTF_8).contains(text)
        }
    }

    /** Waits until the current PTY size (the latest window-size change, or the initial PTY) is [size]. */
    fun awaitPtySize(size: PtySize, timeout: Duration = 5.seconds) {
        awaitCondition(timeout, { "PTY sizes $ptySizes never reached $size" }) { sizes.lastOrNull() == size }
    }

    fun send(text: String) = send(text.toByteArray(Charsets.UTF_8))

    fun send(bytes: ByteArray) {
        synchronized(stdout) {
            stdout.write(bytes)
            stdout.flush()
        }
    }

    /** Writes [text] to the shell's stderr, which reaches the client as SSH extended data. */
    fun sendError(text: String) {
        synchronized(stderr) {
            stderr.write(text.toByteArray(Charsets.UTF_8))
            stderr.flush()
        }
    }

    /** Ends the remote process with [status], as when the user types `exit`. */
    fun exit(status: Int) {
        exitCallback.onExit(status)
    }

    /** Closes the TCP connection at once with no SSH goodbye, as when the network drops. */
    fun dropConnection() {
        channel.session.ioSession.close(true)
    }

    override fun setInputStream(`in`: InputStream) {
        stdin = `in`
    }

    override fun setOutputStream(out: OutputStream) {
        stdout = out
    }

    override fun setErrorStream(err: OutputStream) {
        stderr = err
    }

    override fun setExitCallback(callback: ExitCallback) {
        exitCallback = callback
    }

    override fun start(channel: ChannelSession, env: Environment) {
        this.channel = channel
        terminalType = env.env[Environment.ENV_TERM]
        environment = env.env.toMap()
        recordSize(env)
        env.addSignalListener({ _, _ -> recordSize(env) }, Signal.WINCH)
        Thread({ echoInput() }, "fake-shell-echo").apply { isDaemon = true }.start()
        onStart(this)
    }

    override fun destroy(channel: ChannelSession) = Unit

    private fun recordSize(env: Environment) {
        val columns = env.env[Environment.ENV_COLUMNS]?.toIntOrNull() ?: return
        val rows = env.env[Environment.ENV_LINES]?.toIntOrNull() ?: return
        sizes += PtySize(columns, rows)
    }

    private fun echoInput() {
        val buffer = ByteArray(4096)
        try {
            while (true) {
                val count = stdin.read(buffer)
                if (count < 0) return
                synchronized(input) { input.write(buffer, 0, count) }
                send(buffer.copyOf(count))
            }
        } catch (_: Exception) {
            // The channel closed; nothing left to echo.
        }
    }
}

internal fun awaitCondition(timeout: Duration, message: () -> String, condition: () -> Boolean) {
    val deadline = System.nanoTime() + timeout.inWholeNanoseconds
    while (!condition()) {
        if (System.nanoTime() > deadline) throw AssertionError(message())
        Thread.sleep(10)
    }
}
