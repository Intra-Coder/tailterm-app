package tech.intrador.tailterm.files

import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import org.connectbot.sshlib.SftpClient
import org.connectbot.sshlib.SftpResult
import tech.intrador.tailterm.HostKeyStore
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.MachineRecords
import tech.intrador.tailterm.session.CloseReason
import tech.intrador.tailterm.session.Dial
import tech.intrador.tailterm.session.FirstContact
import tech.intrador.tailterm.session.HostKey
import tech.intrador.tailterm.session.LoginResult
import tech.intrador.tailterm.session.MachineAddressResolver
import tech.intrador.tailterm.session.SshLogin
import tech.intrador.tailterm.session.SshSessionConnector
import tech.intrador.tailterm.session.VpnRoute

/** How the file browser treats a Machine that has no pinned host key yet. */
sealed interface HostKeyAccess {
    /** Shows the key through [confirm] and proceeds only when it returns true. */
    fun interface Confirm : HostKeyAccess {
        suspend fun confirm(hostKey: HostKey): Boolean
    }
}

/** How the file browser treats a Machine that requires an Approval. */
sealed interface ApprovalAccess {
    /** Keeps the login waiting, reporting the Approval URL through [onRequired], like a Session. */
    class Wait(val onRequired: (String) -> Unit = {}) : ApprovalAccess
}

/** How an attempt to open Remote files ended. */
sealed interface RemoteFilesOpenResult {
    /** Connected and opened the SFTP subsystem; [files] is the file browser. */
    class Opened(val files: RemoteFiles) : RemoteFilesOpenResult

    /** The login ended as a Session would, with [reason]. */
    data class Failed(val reason: CloseReason) : RemoteFilesOpenResult

    /** The Machine answered SSH but does not serve the SFTP subsystem. */
    data object SftpUnavailable : RemoteFilesOpenResult
}

/**
 * Opens Remote files for a Machine: the same credential-free `none` login as a Session, on a
 * connection of its own, then the SFTP subsystem on that connection.
 *
 * The UI talks to [RemoteFiles]; the only way in is [open]. Host-key verification is shared with
 * Sessions through [SshSessionConnector] and the same [HostKeyStore], so a key refused here is
 * refused there and a key confirmed here is remembered there.
 */
class RemoteFilesConnector private constructor(
    private val sessionConnector: SshSessionConnector,
    private val dispatcher: CoroutineDispatcher,
    /** Runs after SFTP opened but before [open] returns; only the test constructor sets it. */
    private val onOpened: (() -> Unit)?,
    private val wrapSftp: ((SftpClient) -> SftpClient)?,
) {
    /** A connector that opens its own SSH connections, as the app uses. */
    constructor(
        port: Int = 22,
        handshakeTimeout: Duration = 30.seconds,
        approvalTimeout: Duration = SshSessionConnector.DEFAULT_APPROVAL_TIMEOUT,
        dispatcher: CoroutineDispatcher = Dispatchers.IO,
        hostKeys: HostKeyStore = InMemoryHostKeyStore(),
        routeObservation: (Machine) -> VpnRoute = { VpnRoute.Unknown },
        resolver: MachineAddressResolver = MachineAddressResolver.System,
        records: MachineRecords = MachineRecords(),
    ) : this(
        sessionConnector = SshSessionConnector(
            port = port,
            handshakeTimeout = handshakeTimeout,
            approvalTimeout = approvalTimeout,
            dispatcher = dispatcher,
            hostKeys = hostKeys,
            routeObservation = routeObservation,
            resolver = resolver,
            records = records,
        ),
        dispatcher = dispatcher,
        onOpened = null,
        wrapSftp = null,
    )

    /**
     * A connector whose TCP connections reach the fake server through [dial]; [onOpened] runs
     * after SFTP opened but before [open] returns, so a test can cancel at that instant.
     * [wrapSftp] lets a test inject failures at the SFTP client boundary.
     */
    internal constructor(
        port: Int,
        handshakeTimeout: Duration = 30.seconds,
        approvalTimeout: Duration = SshSessionConnector.DEFAULT_APPROVAL_TIMEOUT,
        dispatcher: CoroutineDispatcher = Dispatchers.IO,
        hostKeys: HostKeyStore = InMemoryHostKeyStore(),
        routeObservation: (Machine) -> VpnRoute = { VpnRoute.Unknown },
        resolver: MachineAddressResolver = MachineAddressResolver.System,
        dial: Dial,
        onOpened: (() -> Unit)? = null,
        wrapSftp: ((SftpClient) -> SftpClient)? = null,
        records: MachineRecords = MachineRecords(),
    ) : this(
        sessionConnector = SshSessionConnector(
            port = port,
            handshakeTimeout = handshakeTimeout,
            approvalTimeout = approvalTimeout,
            dispatcher = dispatcher,
            hostKeys = hostKeys,
            routeObservation = routeObservation,
            resolver = resolver,
            dial = dial,
            records = records,
        ),
        dispatcher = dispatcher,
        onOpened = onOpened,
        wrapSftp = wrapSftp,
    )

    /**
     * Opens [machine] as its Login user. [hostKeyAccess] decides first contact: by default a
     * first-use key is declined, so a Machine with no pinned key is never logged in to.
     * [approvalAccess] reports the Approval the login waits for. [onHostKeyMismatch] gets a key
     * that matches no pin, before any login is attempted, exactly as a Session reports it.
     */
    suspend fun open(
        machine: Machine,
        hostKeyAccess: HostKeyAccess = HostKeyAccess.Confirm { false },
        approvalAccess: ApprovalAccess = ApprovalAccess.Wait(),
        onHostKeyMismatch: (HostKey) -> Unit = {},
    ): RemoteFilesOpenResult {
        val attempt = OpenAttempt()
        try {
            return withContext(dispatcher) {
                val firstContact = when (hostKeyAccess) {
                    is HostKeyAccess.Confirm -> FirstContact.AskOwner { hostKeyAccess.confirm(it) }
                }
                val onApprovalRequired = when (approvalAccess) {
                    is ApprovalAccess.Wait -> approvalAccess.onRequired
                }
                openAfterLogin(
                    sessionConnector.logIn(machine, firstContact, onHostKeyMismatch, onApprovalRequired),
                    attempt,
                )
            }
        } catch (e: CancellationException) {
            // The caller left as the connection or the SFTP channel completed: nobody else owns
            // them, and prompt cancellation of withContext discards the result.
            withContext(NonCancellable) { attempt.close() }
            throw e
        }
    }

    private suspend fun openAfterLogin(result: LoginResult, attempt: OpenAttempt): RemoteFilesOpenResult =
        when (result) {
            is LoginResult.Failed -> RemoteFilesOpenResult.Failed(result.reason)
            is LoginResult.LoggedIn -> {
                attempt.login = result.login
                openSftp(result.login, attempt)
            }
        }

    private suspend fun openSftp(login: SshLogin, attempt: OpenAttempt): RemoteFilesOpenResult =
        when (val result = login.openSftp()) {
            is SftpResult.Success -> {
                val sftp = wrapSftp?.invoke(result.value) ?: result.value
                val files = SftpRemoteFiles(login, sftp, dispatcher)
                attempt.files = files
                attempt.login = null
                onOpened?.invoke()
                RemoteFilesOpenResult.Opened(files)
            }

            is SftpResult.ServerError -> {
                attempt.login = null
                login.close()
                RemoteFilesOpenResult.Failed(CloseReason.Unreachable(result.message))
            }

            is SftpResult.ProtocolError -> {
                val authenticated = login.isAuthenticated
                attempt.login = null
                login.close()
                if (authenticated) {
                    RemoteFilesOpenResult.SftpUnavailable
                } else {
                    RemoteFilesOpenResult.Failed(CloseReason.Dropped(result.message))
                }
            }

            is SftpResult.IoError -> {
                val authenticated = login.isAuthenticated
                attempt.login = null
                login.close()
                if (authenticated) {
                    RemoteFilesOpenResult.SftpUnavailable
                } else {
                    RemoteFilesOpenResult.Failed(CloseReason.Dropped(result.cause.message))
                }
            }
        }

    /** The login and, once opened, the SFTP channel owned by one [open] call until it returns. */
    private class OpenAttempt {
        var login: SshLogin? = null
        var files: RemoteFiles? = null

        suspend fun close() {
            val files = files
            val login = login
            this.files = null
            this.login = null
            files?.close()
            login?.close()
        }
    }
}
