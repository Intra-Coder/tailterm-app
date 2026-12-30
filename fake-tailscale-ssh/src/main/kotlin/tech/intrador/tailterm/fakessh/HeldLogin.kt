package tech.intrador.tailterm.fakessh

import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import org.apache.sshd.common.SshConstants
import org.apache.sshd.common.session.Session
import org.apache.sshd.common.util.buffer.ByteArrayBuffer
import org.apache.sshd.server.session.ServerSession
import org.apache.sshd.server.session.ServerUserAuthService
import org.apache.sshd.server.session.ServerUserAuthServiceFactory

/**
 * A `none` login the server holds open, as Tailscale SSH check mode does while it waits for the
 * Approval. The banner has already been sent; the test decides how the wait ends.
 */
class HeldLogin internal constructor(
    /** The Login user the client asked for. */
    val user: String,
    private val session: ServerSession,
) {
    /** Completes the held request with success, as Tailscale does once the Approval is granted. */
    fun grant() {
        val service = session.getService(HoldingUserAuthService::class.java)
            ?: throw AssertionError("The login is no longer held")
        service.grant()
    }

    /** Sends [banner] while the login stays held, as Tailscale does when it asks again. */
    fun sendBanner(banner: String) {
        session.writePacket(bannerPacket(banner))
    }

    /** Sends [banner], then refuses the held request with an authentication failure. */
    fun refuse(banner: String) {
        val service = session.getService(HoldingUserAuthService::class.java)
            ?: throw AssertionError("The login is no longer held")
        session.writePacket(bannerPacket(banner)).addListener { service.refuse() }
    }

    /** Breaks the connection with no banner and no authentication reply, as a lost network does. */
    fun drop() {
        session.ioSession.close(true)
    }

    /**
     * Ends the wait as Tailscale's Reject does: [banner] is sent and the transport closes with no
     * authentication reply.
     */
    fun deny(banner: String = "tailscale: access denied") {
        session.writePacket(bannerPacket(banner)).addListener { session.ioSession.close(true) }
    }

    private fun bannerPacket(banner: String) = session.createBuffer(SshConstants.SSH_MSG_USERAUTH_BANNER).apply {
        putString(banner)
        putString("")
    }

    /** Waits until the client has closed the connection. */
    fun awaitClientGone(timeout: Duration = 5.seconds) {
        awaitCondition(timeout, { "The client of the held login for $user never disconnected" }) { !session.isOpen }
    }
}

/** User authentication service whose held `none` request a test can complete later. */
internal class HoldingUserAuthService(session: Session) : ServerUserAuthService(session) {
    fun grant() = asyncAuth(SshConstants.SSH_MSG_USERAUTH_REQUEST.toInt(), ByteArrayBuffer(), true)

    fun refuse() = asyncAuth(SshConstants.SSH_MSG_USERAUTH_REQUEST.toInt(), ByteArrayBuffer(), false)
}

internal object HoldingUserAuthServiceFactory : ServerUserAuthServiceFactory() {
    override fun create(session: Session) = HoldingUserAuthService(session)
}
