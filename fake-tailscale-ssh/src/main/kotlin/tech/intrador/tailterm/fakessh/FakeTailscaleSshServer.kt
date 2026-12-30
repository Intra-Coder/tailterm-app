package tech.intrador.tailterm.fakessh

import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.file.AccessDeniedException
import java.nio.file.CopyOption
import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.FileSystem
import java.nio.file.LinkOption
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.time.Duration
import kotlin.time.Duration.Companion.nanoseconds
import kotlin.time.Duration.Companion.seconds
import org.apache.sshd.common.SshConstants
import org.apache.sshd.common.config.keys.KeyUtils
import org.apache.sshd.common.config.keys.PublicKeyEntry
import org.apache.sshd.common.digest.BuiltinDigests
import org.apache.sshd.common.file.virtualfs.VirtualFileSystemFactory
import org.apache.sshd.common.keyprovider.KeyPairProvider
import org.apache.sshd.common.session.SessionContext
import org.apache.sshd.common.util.buffer.Buffer
import org.apache.sshd.common.util.buffer.ByteArrayBuffer
import org.apache.sshd.server.Environment
import org.apache.sshd.server.ExitCallback
import org.apache.sshd.server.SshServer
import org.apache.sshd.server.auth.AbstractUserAuthFactory
import org.apache.sshd.server.auth.UserAuthNone
import org.apache.sshd.server.auth.keyboard.DefaultKeyboardInteractiveAuthenticator
import org.apache.sshd.server.auth.keyboard.InteractiveChallenge
import org.apache.sshd.server.auth.keyboard.UserAuthKeyboardInteractiveFactory
import org.apache.sshd.server.auth.password.PasswordAuthenticator
import org.apache.sshd.server.auth.password.UserAuthPasswordFactory
import org.apache.sshd.server.auth.pubkey.PublickeyAuthenticator
import org.apache.sshd.server.auth.pubkey.UserAuthPublicKeyFactory
import org.apache.sshd.server.command.Command
import org.apache.sshd.server.command.CommandFactory
import org.apache.sshd.server.channel.ChannelSession
import org.apache.sshd.server.session.ServerSession
import org.apache.sshd.server.session.ServerConnectionServiceFactory
import org.apache.sshd.server.shell.ShellFactory
import org.apache.sshd.server.subsystem.SubsystemFactory
import org.apache.sshd.sftp.server.AbstractSftpEventListenerAdapter
import org.apache.sshd.sftp.server.SftpEventListener
import org.apache.sshd.sftp.server.SftpSubsystem
import org.apache.sshd.sftp.server.SftpSubsystemFactory

/** One user authentication request the server received. */
data class AuthAttempt(val user: String, val method: String)

/** One exec request the server received: its [command] and the [connection] it arrived on. */
data class ExecRequest(val connection: Long, val command: String)

/**
 * The network between the Machine and the phone, for SFTP: every reply arrives [roundTrip] after
 * it was ready, and replies share one line of [bytesPerSecond], so each waits for the ones sent
 * before it.
 */
data class SftpLink(val bytesPerSecond: Long = Long.MAX_VALUE, val roundTrip: Duration = Duration.ZERO)

/**
 * In-process SSH server on 127.0.0.1 that mimics Tailscale SSH for JVM tests.
 *
 * Like Tailscale SSH it grants access through the `none` method to [acceptedUsers] and refuses
 * every other user. It also advertises `publickey`, `keyboard-interactive` and `password` and
 * refuses them, so a client that falls back to a credential shows up in [authAttempts].
 *
 * Each shell or exec request starts a [FakeShell]; retrieve it with [awaitShell]. An exec request
 * whose command is a key of [commandOutputs] is answered on its own instead: the server writes the
 * mapped text and exits with status 0. With [sftpRoot] set, an exec of `mv …` runs for real in a
 * `/bin/sh` on the SFTP folder ([ShellSave]), as the replace step of a save runs on a Machine.
 * Every exec is recorded in [execRequests].
 *
 * For a user in [checkModeBanners] the `none` request is held like Tailscale SSH check mode: the
 * mapped banner is sent and the login waits until the test ends it through [awaitHeldLogin].
 */
class FakeTailscaleSshServer(
    hostKey: KeyPair = generateHostKey(),
    private val acceptedUsers: Set<String> = setOf("alex"),
    private val refusalBanners: Map<String, String> = emptyMap(),
    private val commandOutputs: Map<String, String> = emptyMap(),
    /** Further host keys of other types offered next to [hostKey], as a Machine with several key types does. */
    private val extraHostKeys: List<KeyPair> = emptyList(),
    private val checkModeBanners: Map<String, String> = emptyMap(),
    /** Root for the SFTP subsystem, with the Login user's home at `/`; null refuses SFTP. */
    private val sftpRoot: Path? = null,
    /** The Login user's home folder inside the SFTP root, as an absolute path; `/` by default. */
    private val sftpHome: String = "/",
    /** Accept the SFTP subsystem and then close it, as `TS_SSH_DISABLE_SFTP` does. */
    private val sftpDisabled: Boolean = false,
    /** Extra SFTP server behaviour for a test, such as dropping the connection. */
    private val sftpListener: SftpEventListener? = null,
    /** Exec commands for which the connection drops when the request arrives, before they run. */
    private val dropBeforeExec: (String) -> Boolean = { false },
    /** Exec commands the server refuses, as a policy or a broken shell would, with the connection left up. */
    private val refuseExec: (String) -> Boolean = { false },
    /** Delay for a READ reply by file offset; each reply waits independently, like on a relay. */
    private val sftpReadDelay: ((Long) -> Duration)? = null,
    /** The network every SFTP reply crosses; null for loopback as it is. */
    private val sftpLink: SftpLink? = null,
    /** Maximum data bytes returned per READ, even if the client requested more. */
    private val sftpReadLimit: Int = Int.MAX_VALUE,
    /**
     * SFTP paths for which STAT and LSTAT fail with `SSH_FX_PERMISSION_DENIED`, as they do on a
     * Machine whose folders the Login user cannot traverse. MINA reads attributes leniently and
     * answers them empty rather than failing the request, so a chmod alone does not reproduce
     * what a real server says; this injection does.
     */
    private val sftpStatDenied: (String) -> Boolean = { false },
    /**
     * SFTP paths for which STAT alone fails with `SSH_FX_PERMISSION_DENIED` while LSTAT still
     * answers, as on a Machine where following a path is refused but naming it is not.
     */
    private val sftpFollowingStatDenied: (String) -> Boolean = { false },
    /**
     * SFTP paths for which LSTAT alone fails with `SSH_FX_PERMISSION_DENIED` while STAT and
     * READLINK still answer: the split opposite to [sftpFollowingStatDenied].
     */
    private val sftpLinkStatDenied: (String) -> Boolean = { false },
    /** Shell setup for controlling the behaviour of Machine utilities during a save. */
    private val saveShellSetup: String = "",
) : AutoCloseable {
    private val attempts = CopyOnWriteArrayList<AuthAttempt>()
    private val commands = CopyOnWriteArrayList<ExecRequest>()
    private val startedShells = LinkedBlockingQueue<FakeShell>()
    private val heldLogins = LinkedBlockingQueue<HeldLogin>()
    private val sftpSessions = LinkedBlockingQueue<ServerSession>()
    private val sftpConnectionIds = CopyOnWriteArrayList<Long>()

    @Volatile
    private var currentHostKey: KeyPair = hostKey

    private val server: SshServer = SshServer.setUpDefaultServer().apply {
        host = "127.0.0.1"
        port = 0
        // Read on every key exchange, so changeHostKey() takes effect at the next one.
        keyPairProvider = object : KeyPairProvider {
            override fun loadKeys(session: SessionContext?): Iterable<KeyPair> = listOf(currentHostKey) + extraHostKeys
        }
        serviceFactories = listOf(HoldingUserAuthServiceFactory, ServerConnectionServiceFactory.INSTANCE)
        userAuthFactories = listOf(
            NoneAuthFactory(),
            UserAuthPublicKeyFactory.INSTANCE,
            UserAuthKeyboardInteractiveFactory.INSTANCE,
            UserAuthPasswordFactory.INSTANCE,
        )
        publickeyAuthenticator = PublickeyAuthenticator { user, _, _ -> record(user, "publickey"); false }
        passwordAuthenticator = PasswordAuthenticator { user, _, _ -> record(user, "password"); false }
        keyboardInteractiveAuthenticator = RecordingKeyboardInteractive()
        // Handed to tests only once started, so send() and exit() have their streams.
        shellFactory = ShellFactory { FakeShell(command = null, onStart = startedShells::add) }
        commandFactory = CommandFactory { channel, command ->
            commands += ExecRequest(channel.session.ioSession.id, command)
            // MINA answers the exec request with a failure when no command can be created.
            if (refuseExec(command)) throw IOException("exec refused: $command")
            val output = commandOutputs[command]
            when {
                dropBeforeExec(command) -> DroppingCommand()
                // With SFTP, the save command runs in the SFTP folder, as on a Machine.
                sftpRoot != null && output == null && command.startsWith("sh -c ") ->
                    ShellSave(sftpRoot, command, saveShellSetup)
                else -> FakeShell(command) { shell ->
                    if (output == null) startedShells.add(shell) else answer(shell, output)
                }
            }
        }
        when {
            sftpDisabled -> subsystemFactories = listOf(DisabledSftpFactory)
            sftpRoot != null -> {
                fileSystemFactory = VirtualFileSystemFactory(sftpRoot)
                subsystemFactories = listOf(RecordingSftpFactory(sftpFactory()))
            }
        }
        start()
    }

    val host: String get() = server.host

    val port: Int get() = server.port

    /** The host key fingerprint as OpenSSH prints it, e.g. `SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU`. */
    val hostKeyFingerprint: String get() = KeyUtils.getFingerPrint(BuiltinDigests.sha256, currentHostKey.public)

    /** The public host key as one OpenSSH `type base64` line, as `sshHostKeys` in `tailscale status` lists it. */
    val hostKeyLine: String get() = PublicKeyEntry.toString(currentHostKey.public)

    /** Presents [hostKey] from the next key exchange on, as a reinstalled or impersonated Machine would. */
    fun changeHostKey(hostKey: KeyPair) {
        currentHostKey = hostKey
    }

    /** Starts a key re-exchange on every open connection. */
    fun rekey() {
        server.activeSessions.forEach { (it as ServerSession).reExchangeKeys() }
    }

    /** Every authentication request received, in order. */
    val authAttempts: List<AuthAttempt> get() = attempts.toList()

    /** Every exec request received, in order, with the connection it came on. */
    val execRequests: List<ExecRequest> get() = commands.toList()

    /** The connection of each SFTP subsystem request received so far, in order. */
    val sftpConnections: List<Long> get() = sftpConnectionIds.toList()

    /** Waits for the next shell or exec request and returns its scripted process. */
    fun awaitShell(timeout: Duration = 5.seconds): FakeShell =
        startedShells.poll(timeout.inWholeMilliseconds, TimeUnit.MILLISECONDS)
            ?: throw AssertionError("No shell started within $timeout")

    /** Waits for the next login held in check mode; its banner has already been sent. */
    fun awaitHeldLogin(timeout: Duration = 5.seconds): HeldLogin =
        heldLogins.poll(timeout.inWholeMilliseconds, TimeUnit.MILLISECONDS)
            ?: throw AssertionError("No login held within $timeout")

    /**
     * Waits until the SFTP subsystem has been requested and the client has closed the connection,
     * as it must when the opening is cancelled. [awaitSftpSubsystemHook] can hold the request.
     */
    fun awaitSftpSessionClosed(timeout: Duration = 5.seconds) {
        val session = sftpSessions.poll(timeout.inWholeMilliseconds, TimeUnit.MILLISECONDS)
            ?: throw AssertionError("No SFTP subsystem requested within $timeout")
        awaitCondition(timeout, { "The SFTP client is still connected" }) { !session.isOpen }
    }

    /** True when no shell or exec request has arrived that [awaitShell] has not returned. */
    fun noShellStarted(): Boolean = startedShells.isEmpty()

    override fun close() {
        server.stop(true)
    }

    private fun answer(shell: FakeShell, output: String) {
        Thread({
            shell.send(output)
            shell.exit(0)
        }, "fake-command-answer").apply { isDaemon = true }.start()
    }

    private fun sftpFactory(): SftpSubsystemFactory = object : SftpSubsystemFactory() {
        override fun createSubsystem(channel: ChannelSession): Command {
            val subsystem = HomeSftpSubsystem(
                channel, this, sftpHome, sftpReadDelay, sftpLink, sftpReadLimit, sftpStatDenied, sftpFollowingStatDenied,
                sftpLinkStatDenied,
            )
            for (listener in getRegisteredListeners()) subsystem.addSftpEventListener(listener)
            return subsystem
        }
    }.apply {
        addSftpEventListener(RefuseOverwrite)
        sftpListener?.let { addSftpEventListener(it) }
    }

    private inner class RecordingSftpFactory(private val delegate: SftpSubsystemFactory) : SubsystemFactory {
        override fun getName(): String = delegate.name

        override fun createSubsystem(channel: ChannelSession): Command {
            sftpSessions += channel.session
            sftpConnectionIds += channel.session.ioSession.id
            return delegate.createSubsystem(channel)
        }
    }

    private fun record(user: String, method: String) {
        attempts += AuthAttempt(user, method)
    }

    private inner class NoneAuthFactory : AbstractUserAuthFactory("none") {
        override fun createUserAuth(session: ServerSession) = object : UserAuthNone() {
            override fun doAuth(buffer: Buffer, init: Boolean): Boolean? {
                record(username, "none")
                checkModeBanners[username]?.let { message ->
                    val banner = session.createBuffer(SshConstants.SSH_MSG_USERAUTH_BANNER)
                    banner.putString(message)
                    banner.putString("")
                    session.writePacket(banner).addListener { heldLogins += HeldLogin(username, session) }
                    return null
                }
                refusalBanners[username]?.let { message ->
                    val banner = session.createBuffer(SshConstants.SSH_MSG_USERAUTH_BANNER)
                    banner.putString(message)
                    banner.putString("")
                    session.writePacket(banner).addListener { session.ioSession.close(true) }
                    return false
                }
                return username in acceptedUsers
            }
        }
    }

    private inner class RecordingKeyboardInteractive : DefaultKeyboardInteractiveAuthenticator() {
        override fun generateChallenge(
            session: ServerSession,
            username: String,
            lang: String?,
            subMethods: String?,
        ): InteractiveChallenge? {
            record(username, "keyboard-interactive")
            return super.generateChallenge(session, username, lang, subMethods)
        }

        override fun authenticate(session: ServerSession, username: String, responses: List<String>): Boolean = false
    }

    companion object {
        /** A fresh ECDSA P-256 host key; use two to tell Machines apart. */
        fun generateHostKey(): KeyPair = generateEcKey(256)

        /** A fresh ECDSA host key on the NIST curve of [bits] (256, 384 or 521). */
        fun generateEcKey(bits: Int): KeyPair =
            KeyPairGenerator.getInstance("EC").apply { initialize(bits) }.generateKeyPair()

        /** [hostKey]'s public half as one OpenSSH `type base64` line. */
        fun hostKeyLine(hostKey: KeyPair): String = PublicKeyEntry.toString(hostKey.public)
    }
}

/**
 * A plain SFTP v3 rename does not replace an existing file, as pkg/sftp's server (and the Linux
 * rename without `REPLACE_EXISTING` that MINA uses) does. MINA already refuses it; this makes the
 * fake fail even if a future version changes its default.
 */
private object RefuseOverwrite : AbstractSftpEventListenerAdapter() {
    override fun moving(session: ServerSession, srcPath: Path, dstPath: Path, opts: Collection<CopyOption>) {
        if (Files.exists(dstPath, LinkOption.NOFOLLOW_LINKS) && StandardCopyOption.REPLACE_EXISTING !in opts) {
            throw FileAlreadyExistsException(dstPath.toString())
        }
    }
}

/** The SFTP subsystem accepted and closed at once, as Tailscale with `TS_SSH_DISABLE_SFTP` does. */
private object DisabledSftpFactory : SubsystemFactory {
    override fun getName(): String = "sftp"

    override fun createSubsystem(channel: ChannelSession): Command = DisabledSftpCommand()
}

private class DisabledSftpCommand : Command {
    private lateinit var stderr: OutputStream
    private lateinit var exitCallback: ExitCallback

    override fun setInputStream(`in`: InputStream) = Unit

    override fun setOutputStream(out: OutputStream) = Unit

    override fun setErrorStream(err: OutputStream) {
        stderr = err
    }

    override fun setExitCallback(callback: ExitCallback) {
        exitCallback = callback
    }

    override fun start(channel: ChannelSession, env: Environment) {
        stderr.write("sftp disabled\r\n".toByteArray(Charsets.UTF_8))
        stderr.flush()
        exitCallback.onExit(1)
    }

    override fun destroy(channel: ChannelSession) = Unit
}

/** An SFTP subsystem whose Login user's home is [home] instead of the filesystem root. */
private class HomeSftpSubsystem(
    channel: ChannelSession,
    configurator: SftpSubsystemFactory,
    private val home: String,
    private val readDelay: ((Long) -> Duration)?,
    private val link: SftpLink?,
    private val readLimit: Int,
    private val statDenied: (String) -> Boolean,
    private val followingStatDenied: (String) -> Boolean,
    private val linkStatDenied: (String) -> Boolean,
) : SftpSubsystem(channel, configurator) {
    private var replyDelay = Duration.ZERO

    /** When [link]'s line has carried every reply sent so far, as [System.nanoTime]. MINA's SFTP thread only. */
    private var lineFreeAt = System.nanoTime()

    override fun setFileSystem(fileSystem: FileSystem) {
        super.setFileSystem(fileSystem)
        defaultDir = fileSystem.getPath(home).toAbsolutePath().normalize()
    }

    override fun doStat(id: Int, path: String, flags: Int): MutableMap<String, Any> {
        if (statDenied(path) || followingStatDenied(path)) throw AccessDeniedException(path, path, "injected permission denial")
        return super.doStat(id, path, flags)
    }

    override fun doLStat(id: Int, path: String, flags: Int): MutableMap<String, Any> {
        if (statDenied(path) || linkStatDenied(path)) throw AccessDeniedException(path, path, "injected permission denial")
        return super.doLStat(id, path, flags)
    }

    override fun doRead(buffer: Buffer, id: Int) {
        val delay = readDelay ?: return super.doRead(buffer, id)
        val start = buffer.rpos()
        buffer.getBytes() // file handle
        replyDelay = delay(buffer.getLong())
        buffer.rpos(start)
        try {
            super.doRead(buffer, id)
        } finally {
            replyDelay = Duration.ZERO
        }
    }

    override fun doRead(
        id: Int,
        handle: String,
        offset: Long,
        length: Int,
        data: ByteArray,
        dataOffset: Int,
        eof: AtomicReference<Boolean>,
    ): Int = super.doRead(id, handle, offset, minOf(length, readLimit), data, dataOffset, eof)

    override fun send(buffer: Buffer) {
        val delay = replyDelay + (link?.let { arrival(it, buffer.available()) } ?: Duration.ZERO)
        if (delay == Duration.ZERO) return super.send(buffer)
        // MINA processes requests on one thread and reuses the request buffer for the reply.
        // Queue a copy for later so the next request can progress while this one waits.
        val reply = ByteArrayBuffer(buffer.compactData)
        serverSession.factoryManager.scheduledExecutorService.schedule({
            if (!closed.get()) super.send(reply)
        }, delay.inWholeNanoseconds, TimeUnit.NANOSECONDS)
    }

    /** How long from now a reply of [bytes] takes to arrive over [link], behind the ones already on it. */
    private fun arrival(link: SftpLink, bytes: Int): Duration {
        val now = System.nanoTime()
        lineFreeAt = maxOf(lineFreeAt, now) + (bytes * 1e9 / link.bytesPerSecond).toLong()
        return (lineFreeAt - now).nanoseconds + link.roundTrip
    }
}
