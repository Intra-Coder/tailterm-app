package tech.intrador.tailterm.session

/** Everything a [Session] reports, in the order it happens. */
sealed interface SessionEvent {
    /** The Machine presented [hostKey]; the Session waits for the owner's answer. */
    data class HostKeyReceived(val hostKey: HostKey) : SessionEvent

    /**
     * The Machine presented [hostKey], which matches none of its pinned keys. No login is
     * attempted; [Closed] with [CloseReason.HostKeyMismatch] follows.
     */
    data class HostKeyMismatch(val hostKey: HostKey) : SessionEvent

    /**
     * The Machine holds the login until the owner grants the Approval at [url] in the browser
     * (Tailscale SSH check mode). The Session waits and goes on to [Connected] by itself once
     * the Approval is granted. [url] is always an `https` URL on `login.tailscale.com`.
     */
    data class ApprovalRequired(val url: String) : SessionEvent {
        init {
            // The app opens this URL in the browser; nothing else may ever get there.
            require(approvalUrlIn(url) == url) { "Not a Tailscale Approval URL: $url" }
        }
    }

    /** Logged in with an interactive terminal; output and input flow from now on. */
    data object Connected : SessionEvent

    /** Bytes the remote terminal wrote, stdout and stderr interleaved. */
    class Output(val bytes: ByteArray) : SessionEvent

    /** The Machine requested a clipboard write; there is no clipboard read event. */
    data class ClipboardCopy(val text: String) : SessionEvent

    /** The Session ended; it emits nothing after this. */
    data class Closed(val reason: CloseReason) : SessionEvent
}

/** Why a Session ended. */
sealed interface CloseReason {
    /** The attempt failed and the app has no VPN route to the tailnet. */
    data object VpnOff : CloseReason

    /** The remote shell exited with [status]. */
    data class RemoteExit(val status: Long) : CloseReason

    /** The remote shell was killed by [signal] (name without `SIG`). */
    data class RemoteSignal(val signal: String) : CloseReason

    /** The Session dropped after it was established, or while it waited for an Approval. */
    data class Dropped(val detail: String?) : CloseReason

    /**
     * The Machine's name resolved only to addresses outside the tailnet, while a tailnet route
     * exists or may exist; nothing was sent to them. Without a tailnet route this is [VpnOff].
     */
    data object OutsideTailnet : CloseReason

    /** The Machine could not be reached or the SSH handshake failed. */
    data class Unreachable(val detail: String?) : CloseReason

    /** The owner declined the host key; no login was attempted. */
    data object HostKeyDeclined : CloseReason

    /**
     * The Machine presented [presented], which matches none of the keys pinned for it: the ones
     * Tailscale publishes, or the one remembered for a Seed. No login was attempted.
     */
    data class HostKeyMismatch(val presented: HostKey) : CloseReason

    /** The Machine refused the credential-free login. */
    data object LoginRefused : CloseReason

    /** The tailnet SSH policy denied access to the Machine or Login user. */
    data object PolicyDenied : CloseReason

    /** The allowed Login user does not exist on the Machine. */
    data object UnknownLoginUser : CloseReason

    /** The app has no configured account for the Machine. */
    data object LoginUserRequired : CloseReason

    /** Tailscale ended the wait for the Approval without granting it. */
    data object ApprovalDenied : CloseReason

    /** The Approval was not granted in time. */
    data object ApprovalExpired : CloseReason

    /** The owner closed the Session. */
    data object ClosedByOwner : CloseReason
}
