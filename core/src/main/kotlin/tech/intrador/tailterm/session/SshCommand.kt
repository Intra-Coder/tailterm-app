package tech.intrador.tailterm.session

import java.io.ByteArrayOutputStream
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.channels.consumeEach
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.connectbot.sshlib.SessionExit
import org.connectbot.sshlib.SshSession

private val EXIT_STATUS_GRACE = 5.seconds

/** What running one command on a Machine produced. */
sealed interface CommandResult {
    /** The command ran; [exitStatus] is null when the Machine reported none. */
    data class Completed(val exitStatus: Long?, val output: String) : CommandResult

    /** The command could not run or its connection broke; see [reason]. */
    data class Failed(val reason: CloseReason) : CommandResult

    /**
     * The Machine answered that it would not open the session channel or run the command, so the
     * command did not run; [detail] says which. A refusal is an answer: the connection was up.
     */
    data class Refused(val detail: String) : CommandResult
}

/**
 * Runs [command] on [target]'s Machine without a terminal over a credential-free login and
 * collects its standard output, all within [SshTarget.commandTimeout].
 *
 * The owner is never asked about the host key: it must match the Machine's pinned keys, and a
 * Machine without any is trusted on first contact and its key remembered. This serves Seed
 * queries (ADR 0001). Standard error is read and discarded.
 */
internal suspend fun runSshCommand(target: SshTarget, command: String): CommandResult {
    var reachedMachine = false
    return withTimeoutOrNull(target.commandTimeout) {
        try {
            when (val login = target.logIn(FirstContact.Trust, onKeyExchanged = { reachedMachine = true })) {
                is LoginResult.Failed -> CommandResult.Failed(login.reason)
                is LoginResult.LoggedIn -> try {
                    login.login.runCommand(command)
                } finally {
                    login.login.close()
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            dropped(e.message)
        }
    } ?: CommandResult.Failed(
        if (reachedMachine) CloseReason.Dropped("timeout") else target.unreachable("timeout", reached = false),
    )
}

/**
 * Runs [command] on a channel of this login, without a terminal, and collects its standard
 * output; standard error is read and discarded. The connection stays open for other channels.
 */
internal suspend fun SshLogin.runCommand(command: String): CommandResult {
    var session: SshSession? = null
    try {
        session = openSession() ?: return CommandResult.Refused("session channel refused")
        if (!session.requestExec(command)) return CommandResult.Refused("exec refused")
        val output = collectOutput(session)
        return when (val exit = withTimeoutOrNull(EXIT_STATUS_GRACE) { session.exitInfo.await() }) {
            is SessionExit.Status -> CommandResult.Completed(exit.code, output)
            is SessionExit.Signal -> dropped("killed by ${exit.signalName}")
            null -> dropped(null)
        }
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        return dropped(e.message)
    } finally {
        withContext(NonCancellable) { ignoringFailure { session?.close() } }
    }
}

private suspend fun collectOutput(session: SshSession): String = coroutineScope {
    val stderr = launch { session.stderr.consumeEach { } }
    val stdout = ByteArrayOutputStream()
    for (bytes in session.stdout) stdout.write(bytes)
    stderr.cancel()
    // Not toString(Charset), which Android only has from API 33.
    stdout.toByteArray().decodeToString()
}

private fun dropped(detail: String?) = CommandResult.Failed(CloseReason.Dropped(detail))
