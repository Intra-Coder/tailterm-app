package tech.intrador.tailterm.session

import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.connectbot.sshlib.AuthHandler
import org.connectbot.sshlib.AuthPublicKey
import org.connectbot.sshlib.AuthResult
import org.connectbot.sshlib.ConnectResult
import org.connectbot.sshlib.HostKeyVerifier
import org.connectbot.sshlib.KeyboardInteractiveCallback
import org.connectbot.sshlib.PublicKey
import org.connectbot.sshlib.SftpClient
import org.connectbot.sshlib.SftpResult
import org.connectbot.sshlib.SshClient
import org.connectbot.sshlib.SshSession
import org.connectbot.sshlib.transport.Transport
import org.connectbot.sshlib.transport.TransportException
import org.connectbot.sshlib.transport.TransportFactory

private val KEEPALIVE_INTERVAL = 15.seconds
private val AUTH_DISCONNECT_GRACE = 1.seconds
private val REKEY_CAUSE_GRACE = 1.seconds

/** Give a close following a Reject banner time to reach the client before reporting another Approval. */
private val LATER_APPROVAL_GRACE = 1.seconds

/** What sshlib 0.6.11 reports when a re-exchange presents a host key other than the first one. */
private const val SSHLIB_REKEY_KEY_CHANGED = "Host key changed during re-key"

/** How a login treats the host key of a Machine that has no pinned keys yet. */
internal sealed interface FirstContact {
    /** The key is trusted and remembered without asking anyone; Seed queries (ADR 0001). */
    data object Trust : FirstContact

    /**
     * The key is shown to the owner through [confirm], and the login waits for the answer it
     * returns; a confirmed key is remembered, a declined one ends the login as
     * [CloseReason.HostKeyDeclined].
     */
    class AskOwner(val confirm: suspend (HostKey) -> Boolean) : FirstContact
}

/** How a login ended. */
internal sealed interface LoginResult {
    /** Logged in; the caller opens its channels on [login] and closes it. */
    class LoggedIn(val login: SshLogin) : LoginResult

    /** No login; nothing was left open. */
    data class Failed(val reason: CloseReason) : LoginResult
}

/**
 * Logs in to [SshTarget.machine] without any credential, the one login path every SSH connection
 * of the app takes, whatever channel it opens next:
 *
 * 1. Resolves the Machine and keeps only its tailnet addresses ([SshTarget.resolve]).
 * 2. Checks every host key the Machine presents, re-exchanges included, before any login: a
 *    Machine with pinned keys must present one of them, otherwise [onHostKeyMismatch] gets the key
 *    and the login fails with [CloseReason.HostKeyMismatch]; a Machine without pins is handled as
 *    [firstContact] says.
 * 3. Authenticates with SSH `none` only, reporting each Approval URL to [onApprovalRequired] and
 *    waiting up to [SshTarget.approvalTimeout] (see [authenticateWithoutCredential]).
 *
 * [SshTarget.handshakeTimeout] bounds reaching the Machine and receiving its host key; the time
 * the owner takes to answer [FirstContact.AskOwner] does not count. [onKeyExchanged] runs once
 * the key exchange succeeded, before the login.
 */
internal suspend fun SshTarget.logIn(
    firstContact: FirstContact,
    onHostKeyMismatch: (HostKey) -> Unit = {},
    onApprovalRequired: (String) -> Unit = {},
    onKeyExchanged: () -> Unit = {},
): LoginResult {
    resolve()?.let { return LoginResult.Failed(it) }
    val verifier = PinnedHostKey(this, firstContact, onHostKeyMismatch)
    val transport = LoginTransportState()
    val client = client(verifier) {
        // Wrap the selected TCP connection without changing how addresses are tried.
        val dial = checkNotNull(transportFactory)
        transportFactory = TransportFactory { transport.observe(dial.create()) }
        // The owner's host key confirmation happens inside the handshake; see connect().
        handshakeTimeoutMs = 0
        // Traffic for an idle connection. sshlib sends an SSH IGNORE and waits for no answer, so a
        // silently dropped network shows only when TCP gives up on it, which can take many minutes.
        keepAliveIntervalMs = KEEPALIVE_INTERVAL.inWholeMilliseconds
        // Channels come and go on one login; only SshLogin.close() ends the connection.
        autoDisconnectOnLastChannelClose = false
    }
    // Watch once, from the handshake through channel teardown: sshlib emits a disconnect once.
    val watch = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
    val disconnect = watch.async(start = CoroutineStart.UNDISPATCHED) { client.disconnectedFlow.first() }
    var loggedIn = false
    try {
        // Once the owner saw the host key, the Machine was reached whatever happens next.
        val result = connect(client, verifier.ownerAsked)
        val reached = verifier.ownerAsked.isCompleted
        val failure = if (result == null) unreachable("timeout", reached) else failure(result, verifier.mismatch, reached)
        failure?.let { return LoginResult.Failed(it) }
        onKeyExchanged()
        val loginFailure = client.authenticateWithoutCredential(
            machine.loginUser, transport, disconnect, approvalTimeout, onApprovalRequired,
        )
        loginFailure?.let { return LoginResult.Failed(it) }
        loggedIn = true
        return LoginResult.LoggedIn(SshLogin(client, verifier, watch, disconnect))
    } finally {
        if (!loggedIn) {
            watch.cancel()
            withContext(NonCancellable) { ignoringFailure { client.disconnect() } }
        }
    }
}

/** Connects, bounding only the time until the host key arrives or is shown to the owner; null on timeout. */
private suspend fun SshTarget.connect(client: SshClient, ownerAsked: Deferred<Unit>): ConnectResult? = coroutineScope {
    val connecting = async { client.connect() }
    val milestone = withTimeoutOrNull(handshakeTimeout) {
        select {
            connecting.onAwait { }
            ownerAsked.onAwait { }
        }
    }
    if (milestone == null) {
        connecting.cancel()
        null
    } else {
        connecting.await()
    }
}

/**
 * One SSH connection to a Machine, logged in without a credential by [logIn]: the terminal, a
 * command or the SFTP subsystem are channels opened on it. Its host key stays checked at every
 * re-exchange. [close] it when done.
 */
internal class SshLogin internal constructor(
    private val client: SshClient,
    private val verifier: PinnedHostKey,
    private val watch: CoroutineScope,
    private val disconnect: Deferred<Throwable?>,
) {
    /** A session channel, for a terminal or a command; null when the Machine refuses it. */
    suspend fun openSession(): SshSession? = client.openSession()

    /** The SFTP subsystem on a channel of this connection. */
    suspend fun openSftp(): SftpResult<SftpClient> = client.openSftp()

    /** True while the underlying SSH transport is authenticated; false once it dropped. */
    val isAuthenticated: Boolean get() = client.isAuthenticated

    /**
     * Why a channel of this connection ended, given [reason] as the channel saw it: a connection
     * dropped because the Machine presented another host key at a re-exchange is reported as
     * [CloseReason.HostKeyMismatch], with that key passed to the login's mismatch report.
     */
    suspend fun closeReason(reason: CloseReason): CloseReason {
        if (reason !is CloseReason.Dropped || !keyChangedOnRekey()) return reason
        return verifier.mismatchOnRekey() ?: reason
    }

    /** Ends the connection; safe on one already broken, and when called again. */
    suspend fun close() {
        watch.cancel()
        withContext(NonCancellable) { ignoringFailure { client.disconnect() } }
    }

    /**
     * True when the connection broke because the Machine presented another host key at a
     * re-exchange. sshlib refuses that key itself, before any [HostKeyVerifier] sees it, and
     * reports it only as the cause of the disconnect.
     */
    private suspend fun keyChangedOnRekey(): Boolean {
        val cause = withTimeoutOrNull(REKEY_CAUSE_GRACE) { disconnect.await() } ?: return false
        return generateSequence(cause) { it.cause }.any { it.message == SSHLIB_REKEY_KEY_CHANGED }
    }
}

/**
 * Checks every key the Machine presents, at the first key exchange and at each re-exchange.
 *
 * A Machine with pinned keys (published, or remembered) must present one of them; otherwise
 * [onMismatch] gets the key and it is refused, with no prompt. A Machine without pins (a Seed on
 * first contact, or a manual Machine on first use) is handled as [firstContact] says, and the key
 * trusted is remembered for it; a re-exchange must present that same key.
 */
internal class PinnedHostKey(
    private val target: SshTarget,
    private val firstContact: FirstContact,
    private val onMismatch: (HostKey) -> Unit,
) : HostKeyVerifier {
    @Volatile
    private var trusted: PublicKey? = null

    /** The key refused for matching no pin, if any. */
    @Volatile
    var mismatch: HostKey? = null
        private set

    /** Completed once the owner is shown the key, after which the Machine counts as reached. */
    val ownerAsked = CompletableDeferred<Unit>()

    override suspend fun verify(key: PublicKey): Boolean {
        trusted?.let { return it == key }
        val pins = target.pins()
        val accepted = when {
            pins != null -> pins.matches(key).also { if (!it) refuse(key) }
            firstContact is FirstContact.AskOwner -> {
                ownerAsked.complete(Unit)
                firstContact.confirm(hostKey(key)).also { if (it) remember(key) }
            }
            else -> {
                target.hostKeys.pin(target.machine, key)
                true
            }
        }
        if (accepted) trusted = key
        return accepted
    }

    /**
     * After sshlib refused a changed key at a re-exchange: reads the key the Machine presents
     * now on a separate connection that never logs in, and reports it like any mismatch.
     * Null when that key cannot be read or is the trusted one again.
     */
    suspend fun mismatchOnRekey(): CloseReason? {
        val presented = target.presentedHostKey() ?: return null
        if (presented == trusted) return null
        refuse(presented)
        return CloseReason.HostKeyMismatch(hostKey(presented))
    }

    /** Trust on first use: later connections are pinned to the key the owner confirmed. */
    private suspend fun remember(key: PublicKey) {
        try {
            target.hostKeys.pin(target.machine, key)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // Not remembered this time; the owner is asked again on the next connection.
        }
    }

    private fun refuse(key: PublicKey) {
        val presented = hostKey(key)
        mismatch = presented
        onMismatch(presented)
    }
}

/**
 * Logs in as [loginUser] with SSH `none` only. Null means authenticated; otherwise why not.
 * Uses the existing [disconnected] watch because a terminal banner can be followed by EOF,
 * without an auth reply.
 *
 * In Tailscale SSH check mode the Machine holds the `none` request after a banner carrying the
 * Approval URL; [onApprovalRequired] gets that URL and the login keeps waiting, up to [timeout].
 * A later banner with another Approval URL, while the login stays held, is reported the same way.
 */
private suspend fun SshClient.authenticateWithoutCredential(
    loginUser: String,
    transport: LoginTransportState,
    disconnected: Deferred<Throwable?>,
    timeout: Duration,
    onApprovalRequired: (String) -> Unit,
): CloseReason? {
    var approvalRequested = false
    val outcome = withTimeoutOrNull(timeout) {
        coroutineScope {
            val handler = NoneOnly(this, transport, disconnected, onApprovalRequired)
            val auth = async {
                val result = try {
                    authenticate(loginUser, handler)
                } finally {
                    // The reply is known now, even if classifying it or returning it must wait.
                    handler.markAuthEnded()
                }
                when (result) {
                    is AuthResult.Success -> null
                    is AuthResult.Failure -> handler.refused()
                    is AuthResult.Error -> if (result.cause is NoneRefused) handler.refused() else handler.broken(result.message)
                }
            }
            try {
                select {
                    handler.refusal.onAwait { it }
                    auth.onAwait { it }
                    disconnected.onAwait { cause -> handler.broken(cause?.message) }
                }.let(::AuthOutcome)
            } finally {
                approvalRequested = handler.stop()
                auth.cancel()
            }
        }
    }
    return when {
        outcome != null -> outcome.reason
        approvalRequested -> CloseReason.ApprovalExpired
        else -> CloseReason.Unreachable("authentication timeout")
    }
}

/** Teardown of a connection that may already be broken must not mask the close reason. */
internal inline fun ignoringFailure(block: () -> Unit) {
    try {
        block()
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        // Already closed or broken.
    }
}

/** Thrown to stop sshlib from falling back to any method after `none` fails. */
private class NoneRefused : Exception("none authentication refused")

private data class AuthOutcome(val reason: CloseReason?)

/** Records transport failure before sshlib forwards it, under the same monitor as Approval commits. */
private class LoginTransportState {
    var ended = false
        private set

    fun observe(transport: Transport): Transport = object : Transport by transport {
        override suspend fun read(count: Int): ByteArray = recordFailure { transport.read(count) }

        override suspend fun write(data: ByteArray) = recordFailure { transport.write(data) }

        override suspend fun close() {
            markEnded()
            transport.close()
        }
    }

    private inline fun <T> recordFailure(block: () -> T): T = try {
        block()
    } catch (e: TransportException) {
        markEnded()
        throw e
    }

    private fun markEnded() = synchronized(this) { ended = true }
}

/**
 * Offers no credential of any kind; aborts as soon as `none` is refused. Reads Tailscale SSH
 * banners: terminal refusals, the Approval URL, and how a held login ended.
 */
private class NoneOnly(
    private val scope: CoroutineScope,
    private val transport: LoginTransportState,
    private val disconnected: Deferred<Throwable?>,
    private val onApprovalRequired: (String) -> Unit,
) : AuthHandler {
    /** A refusal Tailscale announced; it ends the login at once. */
    val refusal = CompletableDeferred<CloseReason>()

    // Guard banner and auth state with the same monitor that records transport failure.
    /** Completed by the first banner after the last committed Approval. */
    private var bannerAfterApproval = CompletableDeferred<Unit>()

    /** Keep the latest banner for close classification even when it carried an Approval URL. */
    private var approvalBanner: ApprovalBanner? = null

    /** A banner committed as an Approval does not explain a subsequent bare drop. */
    private var committedBanner: ApprovalBanner? = null

    /** The Approval URL last reported; null before the first. */
    private var approvalUrl: String? = null

    /** A later Approval URL, reported only if the login is still held after [LATER_APPROVAL_GRACE]. */
    private var laterApproval: Job? = null

    private var authEnded = false

    /** Use only observed outcomes. sshlib can still have a reply queued privately. */
    private fun loginHeld() = !authEnded && !transport.ended && !disconnected.isCompleted

    fun markAuthEnded() = synchronized(transport) {
        authEnded = true
    }

    /** Why the Machine refused the `none` request. */
    suspend fun refused(): CloseReason {
        if (refusal.isCompleted) return refusal.await()
        return synchronized(transport) {
            if (approvalUrl == null) CloseReason.LoginRefused else approvalBanner?.reason ?: CloseReason.ApprovalDenied
        }
    }

    /**
     * Why the connection broke during the login: what a banner explained, otherwise a dropped
     * Session once the Machine has asked for an Approval, or an unreachable Machine before that.
     */
    suspend fun broken(detail: String?): CloseReason =
        ended() ?: synchronized(transport) {
            if (approvalUrl != null) CloseReason.Dropped(detail) else CloseReason.Unreachable(detail)
        }

    /**
     * Why the connection closed during the login, or null if no banner explained it. The banner
     * may still be queued in sshlib while its auth coroutine has not run [onBanner]; let it drain.
     */
    private suspend fun ended(): CloseReason? = withTimeoutOrNull(AUTH_DISCONNECT_GRACE) {
        val banner = synchronized(transport) { bannerAfterApproval }
        select {
            refusal.onAwait { it }
            banner.onAwait {
                synchronized(transport) { approvalBanner?.takeUnless { it === committedBanner }?.reason }
            }
        }
    }

    /** Stops publication and returns whether the owner was asked for an Approval. */
    fun stop(): Boolean = synchronized(transport) {
        authEnded = true
        laterApproval?.cancel()
        approvalUrl != null
    }

    override suspend fun onBanner(message: String) {
        val text = message.trimEnd()
        val url = approvalUrlIn(message)
        synchronized(transport) {
            if (text == "tailscale: tailnet policy does not permit you to SSH to this node" ||
                text.startsWith("tailscale: tailnet policy does not permit you to SSH as user \"") && text.endsWith('"')
            ) {
                refuse(CloseReason.PolicyDenied)
                return
            }
            if (text.startsWith("tailscale: failed to look up local user \"") && text.endsWith('"')) {
                refuse(CloseReason.UnknownLoginUser)
                return
            }
            if (approvalUrl != null) {
                receiveLaterBanner(text, url)
                return
            }
            approvalUrl = url
        }
        url?.let(onApprovalRequired)
    }

    private fun receiveLaterBanner(text: String, url: String?) {
        // Tailscale's Reject sends its message, then closes, whatever the message holds; a
        // fetch timeout says so. Only a login still held afterwards asks for a new Approval.
        val expired = text == "tailscale: failed to fetch next SSH action"
        if (expired) authEnded = true
        val banner = ApprovalBanner(if (expired) CloseReason.ApprovalExpired else CloseReason.ApprovalDenied)
        approvalBanner = banner
        bannerAfterApproval.complete(Unit)
        if (url == null || url == approvalUrl || !loginHeld()) return
        laterApproval?.cancel()
        laterApproval = scope.launch {
            delay(LATER_APPROVAL_GRACE)
            synchronized(transport) {
                if (!isActive || !loginHeld()) return@launch
                // Commit before an observer can react to the event and close the transport.
                approvalUrl = url
                committedBanner = banner
                if (approvalBanner === banner) bannerAfterApproval = CompletableDeferred()
            }
            onApprovalRequired(url)
        }
    }

    private fun refuse(reason: CloseReason) {
        authEnded = true
        refusal.complete(reason)
    }

    override suspend fun onAuthMethodsAvailable(methods: Set<String>): Nothing {
        markAuthEnded()
        throw NoneRefused()
    }

    override suspend fun onPublicKeysNeeded(): List<AuthPublicKey> = emptyList()

    override suspend fun onSignatureRequest(key: AuthPublicKey, dataToSign: ByteArray): ByteArray? = null

    override suspend fun onKeyboardInteractivePrompt(
        name: String,
        instruction: String,
        prompts: List<KeyboardInteractiveCallback.Prompt>,
    ): List<String>? = null

    override suspend fun onPasswordNeeded(): String? = null

    private class ApprovalBanner(val reason: CloseReason)
}
