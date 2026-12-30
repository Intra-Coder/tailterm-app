package tech.intrador.tailterm.fakessh

import java.io.InputStream
import java.io.OutputStream
import java.nio.file.Path
import org.apache.sshd.server.Environment
import org.apache.sshd.server.ExitCallback
import org.apache.sshd.server.channel.ChannelSession
import org.apache.sshd.server.command.Command

/** Runs a save with a real shell, mapping its three absolute SFTP paths under [root]. */
internal class ShellSave(
    private val root: Path,
    private val command: String,
    private val setup: String,
) : Command {
    private lateinit var stdout: OutputStream
    private lateinit var stderr: OutputStream
    private lateinit var exitCallback: ExitCallback

    override fun setInputStream(`in`: InputStream) = Unit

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
        val process = ProcessBuilder("/bin/sh", "-c", SHIM + "\n" + command)
            .directory(root.toFile())
            .apply {
                environment()["FAKE_ROOT"] = root.toRealPath().toString().trimEnd('/')
                environment()["FAKE_SAVE_SETUP"] = setup
            }
            .start()
        process.outputStream.close()
        Thread({
            val out = Thread { copy(process.inputStream, stdout) }.apply { start() }
            copy(process.errorStream, stderr)
            out.join()
            exitCallback.onExit(process.waitFor())
        }, "fake-shell-save").apply { isDaemon = true }.start()
    }

    override fun destroy(channel: ChannelSession) = Unit

    private fun copy(from: InputStream, to: OutputStream) {
        try {
            from.copyTo(to)
            to.flush()
        } catch (_: Exception) {
            // The channel closed; the exit status no longer reaches anyone.
        }
    }

    private companion object {
        val SHIM = """
            sh() {
              [ "${'$'}#" -eq 11 ] && [ "${'$'}1" = -c ] && [ "${'$'}3" = tailterm-save ] || {
                echo "fake: unexpected save arguments" >&2; return 64;
              }
              script=${'$'}2
              shift 3
              for path in "${'$'}1" "${'$'}2" "${'$'}3"; do
                case "${'$'}path" in /*) ;; *) echo "fake: paths must be absolute" >&2; return 64;; esac
              done
              temporary="${'$'}FAKE_ROOT${'$'}1" original="${'$'}FAKE_ROOT${'$'}2" lock="${'$'}FAKE_ROOT${'$'}3"
              shift 3
              command sh -c "${'$'}FAKE_SAVE_SETUP
              ${'$'}script" tailterm-save "${'$'}temporary" "${'$'}original" "${'$'}lock" "${'$'}@"
            }
        """.trimIndent()
    }
}

/** An exec request whose connection drops before the command runs, as a network loss would. */
internal class DroppingCommand : Command {
    override fun setInputStream(`in`: InputStream) = Unit

    override fun setOutputStream(out: OutputStream) = Unit

    override fun setErrorStream(err: OutputStream) = Unit

    override fun setExitCallback(callback: ExitCallback) = Unit

    override fun start(channel: ChannelSession, env: Environment) {
        channel.session.ioSession.close(true)
    }

    override fun destroy(channel: ChannelSession) = Unit
}
