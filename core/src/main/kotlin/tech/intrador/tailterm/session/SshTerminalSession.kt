package tech.intrador.tailterm.session

import java.util.concurrent.atomic.AtomicBoolean
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.flow.transform
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.connectbot.sshlib.SessionExit
import org.connectbot.sshlib.SshSession

private const val TERMINAL_TYPE = "xterm-256color"
private val EXIT_STATUS_GRACE = 5.seconds

/**
 * Makes a drag scroll `less` and `vim` in the app's tmux session: while a program is on the
 * alternate screen without the mouse, the wheel sends it arrow keys, which tmux by itself does not.
 *
 * tmux's `root` key table serves every session of the Machine, so it stays as it is. The app's
 * session gets a table of its own, `tailterm`: a copy of `root`, the owner's keys included, where
 * only the wheel differs, and the owner's own wheel binding still runs in the other cases. The
 * table is made again on each connection, and `wait-for` makes connections opened at once take
 * turns. If tmux does not list the very same bindings the session keeps `root`: tmux before 3.2
 * loses some of its own, and later ones cannot read back all they list. From 3.3 on they list a
 * line break between two commands as `\;\;`, or `;;` inside braces, and cannot read either, so
 * they are given a line break; `mark` stands for it until `tr`. A binding with `;;` in its text
 * then keeps `root` too. Not caught, because tmux lists it like a separator: a lone `;` given as
 * an argument, before a command's name or in the wheel's binding, acts as one in the app's session.
 *
 * It runs inside tmux once the session is open. Printing anything, or a status other than 0, would
 * show on the screen. `##` is a `#` to `run-shell`, and `=mobile:` is the session of exactly that
 * name. For [TMUX_COMMAND] it is sent as one line, because csh takes no line break inside quotes,
 * and holds no single quote and no double backslash, which fish reads as one.
 */
private val TMUX_WHEEL_SCRIPT = $$"""
    exec >/dev/null 2>&1;
    tmux wait-for -L tailterm;
    trap "tmux wait-for -U tailterm" EXIT;
    [ "$(tmux show-options -gv key-table)" = root ] || exit 0;
    tmux set-option -u -t =mobile: key-table;
    tmux unbind-key -a -T tailterm;
    mark=$(printf "\001");
    copy=$(tmux list-keys -T root | sed "s/-T root/-T tailterm/");
    printf "%s\n" "$copy" | sed "/ [\];[\]; /{ s/ [\]; / ; /g; s/ [\];[\]; /$mark/g; s/^\(bind-key  *\(-r  *\)\{0,1\}-T tailterm  *[^ ][^ ]*  *\)\(.*\)/\1{ \3 }/; }; s/ ;; /$mark/g" | tr "\001" "\n" | tmux source-file -;
    [ "$(tmux list-keys -T tailterm)" = "$copy" ] || { tmux unbind-key -a -T tailterm; exit 0; };
    for wheel in "WheelUpPane Up" "WheelDownPane Down"; do
      set -- $wheel;
      own=$(printf "%s\n" "$copy" | sed -n "s/^bind-key  *\(-r  *\)\{0,1\}-T tailterm  *$1  *//p" | sed "s/ [\]; / ; /g; s/ [\];[\]; /$mark/g; s/ ;; /$mark/g");
      idle="##{&&:##{alternate_on},##{==:##{mouse_any_flag}##{pane_in_mode},00}}";
      printf "%s\n" "bind-key -T tailterm $1 if-shell -F -t = \"$idle\" { send-keys -t = -N 3 $2 } { ${own:-send-keys -M} }" | tr "\001" "\n" | tmux source-file -;
    done;
    tmux set-option -t =mobile: key-table tailterm;
    exit 0
""".trim().lines().joinToString(" ") { it.trim() }

/**
 * Attaches to the app's tmux session, creating it when needed, and turns the mouse on for that
 * session alone, so a drag scrolls it. What comes after the first command never keeps the session
 * from opening. The owner's tmux configuration is left as it is.
 */
private val TMUX_COMMAND =
    """tmux new -A -s mobile \; set-option -q mouse on \; run-shell -b 'exec sh -c '\''$TMUX_WHEEL_SCRIPT'\'''"""

/** What an event weighs in memory besides its content, so that tiny ones count too. */
private const val EVENT_BYTES = 64

/** Bytes held by an event made from the Machine's output, which it can repeat without end; 0 for others. */
private val SessionEvent.outputBytes: Int
    get() = when (this) {
        is SessionEvent.Output -> EVENT_BYTES + bytes.size
        is SessionEvent.ClipboardCopy -> EVENT_BYTES + 2 * text.length
        else -> 0
    }

/** Output that may wait for the collector before the Machine is held back. */
private const val UNREAD_OUTPUT_LIMIT = 1024 * 1024

/** A [Session]: the shared login ([logIn]) with the owner asked about a first-use host key, then a terminal on it. */
internal class SshTerminalSession(
    private val target: SshTarget,
    dispatcher: CoroutineDispatcher,
) : Session {
    private val machine = target.machine
    private val scope = CoroutineScope(SupervisorJob() + dispatcher)
    private val eventChannel = Channel<SessionEvent>(Channel.UNLIMITED)
    private val hostKeyAnswer = CompletableDeferred<Boolean>()
    private val input = Channel<ByteArray>(Channel.UNLIMITED)
    private val windowSize = MutableStateFlow(WindowSize(columns = 80, rows = 24))
    private val finished = AtomicBoolean(false)

    private val modes = TerminalModes()

    /**
     * Bytes of output the collector has not taken yet. At [UNREAD_OUTPUT_LIMIT] the SSH channel is
     * no longer read, so its window closes and the Machine waits, instead of a flood piling up
     * here. Below it everything received is kept here, because sshlib throws away what it still
     * holds when the connection drops.
     */
    private val unread = MutableStateFlow(0)

    override val events: Flow<SessionEvent> = eventChannel.receiveAsFlow().transform {
        emit(it)
        unread.update { bytes -> bytes - it.outputBytes }
    }

    override val takesScroll: Boolean get() = !finished.get() && modes.takesScroll

    override fun scroll(rows: Int, column: Int, row: Int) {
        if (!takesScroll) return
        val bytes = modes.wheel(rows, column, row)
        if (bytes.isNotEmpty()) input.trySend(bytes)
    }

    fun start() {
        scope.launch {
            val reason = try {
                run()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                CloseReason.Dropped(e.message)
            }
            finish(reason)
        }
    }

    override fun acceptHostKey() {
        hostKeyAnswer.complete(true)
    }

    override fun declineHostKey() {
        hostKeyAnswer.complete(false)
    }

    override fun write(bytes: ByteArray) {
        input.trySend(bytes.copyOf())
    }

    override fun resize(size: WindowSize) {
        windowSize.value = size
    }

    override fun close() {
        finish(CloseReason.ClosedByOwner)
        hostKeyAnswer.complete(false)
        input.close()
        scope.cancel()
    }

    private fun emit(event: SessionEvent) {
        eventChannel.trySend(event)
    }

    private fun finish(reason: CloseReason) {
        if (finished.compareAndSet(false, true)) {
            emit(SessionEvent.Closed(reason))
            eventChannel.close()
        }
    }

    private suspend fun run(): CloseReason {
        val askOwner = FirstContact.AskOwner { key ->
            emit(SessionEvent.HostKeyReceived(key))
            hostKeyAnswer.await()
        }
        val login = when (
            val result = target.logIn(
                askOwner,
                onHostKeyMismatch = { emit(SessionEvent.HostKeyMismatch(it)) },
                onApprovalRequired = { emit(SessionEvent.ApprovalRequired(it)) },
            )
        ) {
            is LoginResult.Failed -> return result.reason
            is LoginResult.LoggedIn -> result.login
        }
        var shell: SshSession? = null
        try {
            shell = login.openSession() ?: return CloseReason.Dropped("session channel refused")
            // Many CLIs emit 24-bit colour only when COLORTERM says so; a refusal is harmless.
            shell.requestEnv("COLORTERM", "truecolor")
            val size = windowSize.value
            if (!shell.requestPty(TERMINAL_TYPE, size.columns, size.rows, size.widthPixels, size.heightPixels)) {
                return CloseReason.Dropped("pty refused")
            }
            if (machine.autoTmux) {
                if (!shell.requestExec(TMUX_COMMAND)) return CloseReason.Dropped("exec refused")
            } else if (!shell.requestShell()) {
                return CloseReason.Dropped("shell refused")
            }
            emit(SessionEvent.Connected)
            return login.closeReason(serve(shell, sentSize = size))
        } finally {
            withContext(NonCancellable) { ignoringFailure { shell?.close() } }
            login.close()
        }
    }

    /** Relays output, input and window-size changes until the remote side ends. */
    private suspend fun serve(shell: SshSession, sentSize: WindowSize): CloseReason = coroutineScope {
        // stdout and stderr reach the emulator as one stream, so one filter sees them in that order.
        val filtered = mutableListOf<SessionEvent>()
        val output = Osc52Filter(modes) { filtered += it }
        val ordered = Mutex()
        suspend fun relay(filter: Osc52Filter.() -> Unit) = ordered.withLock {
            output.filter()
            // Taken out first: a relay cancelled halfway must not leave events for the next to repeat.
            val events = filtered.toList()
            filtered.clear()
            for (event in events) {
                if (event.outputBytes > 0) unread.first { it < UNREAD_OUTPUT_LIMIT }
                unread.update { it + event.outputBytes }
                emit(event)
            }
        }
        // sshlib queues stdout and stderr apart: stdout's end leaves stderr to drain, and
        // Tailscale SSH says why it ended a Session on stderr just before closing it.
        var stderrRelayed = 0
        var stderrWaiting = false
        val stderr = launch {
            while (true) {
                stderrWaiting = true
                val bytes = shell.stderr.receiveCatching().getOrNull() ?: break
                stderrWaiting = false
                relay { accept(bytes) }
                stderrRelayed++
            }
        }
        val relays = launch {
            launch { for (bytes in input) shell.write(bytes) }
            launch {
                var current = sentSize
                windowSize.collect {
                    if (it != current) {
                        shell.resizeTerminal(it.columns, it.rows, it.widthPixels, it.heightPixels)
                        current = it
                    }
                }
            }
        }
        for (bytes in shell.stdout) relay { accept(bytes) }
        relays.cancelAndJoin()
        // The channel's end closes stderr too. The bound only guards against a stream left open, so
        // it counts the time with nothing to relay, not the time the collector takes.
        do {
            val before = stderrRelayed
            val ended = withTimeoutOrNull(EXIT_STATUS_GRACE) { stderr.join() } != null
        } while (!ended && !(stderrWaiting && stderrRelayed == before))
        stderr.cancelAndJoin()
        relay { finish() }
        // A server may close the channel without an exit status; treat that as a dropped Session.
        when (val exit = withTimeoutOrNull(EXIT_STATUS_GRACE) { shell.exitInfo.await() }) {
            is SessionExit.Status -> CloseReason.RemoteExit(exit.code)
            is SessionExit.Signal -> CloseReason.RemoteSignal(exit.signalName)
            null -> CloseReason.Dropped(null)
        }
    }
}
