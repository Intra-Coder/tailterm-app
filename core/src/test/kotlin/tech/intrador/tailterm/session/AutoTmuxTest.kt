package tech.intrador.tailterm.session

import java.io.File
import java.nio.file.Files
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer

/** What a Session with auto-tmux runs on the Machine, seen by the Machine's shell and by its tmux. */
class AutoTmuxTest {
    private val owner = "dono'; touch x #"
    private val server = FakeTailscaleSshServer(acceptedUsers = setOf("alex", owner))
    private val connector = SshSessionConnector(resolver = FakeTailnet.default.resolver, dial = FakeTailnet.default.dial, port = server.port)
    private val machineFiles = Files.createTempDirectory("tmux").toFile()

    @After
    fun stopServer() {
        server.close()
        machineFiles.deleteRecursively()
    }

    @Test
    fun aNewSessionOpensInTheAppsTmuxSessionWithTheMouseOn() {
        val opening = "new -A -s mobile ; set-option -q mouse on ; run-shell -b".split(' ')
        assertEquals(opening, tmuxArguments(sentCommand()).dropLast(1))
    }

    @Test
    fun resumingSendsTheSameCommandWhichSetsTheSessionUpAgain() {
        assertEquals(sentCommand(), sentCommand())
    }

    @Test
    fun nothingAboutTheMachineEntersTheCommand() {
        assertEquals(sentCommand(), sentCommand(loginUser = owner))
    }

    @Test
    fun theCommandIsOneLineBecauseCshTakesNoLineBreakInsideQuotes() {
        assertFalse('\n' in sentCommand())
    }

    @Test
    fun theWheelSendsArrowsToAFullScreenProgramWithoutTheMouseAndRunsTheOwnersBindingOtherwise() {
        val run = setUpTheWheel(
            """bind-key    -T root MouseDown1Pane  select-pane -t = \; send-keys -M""",
            """bind-key -r -T root WheelUpPane     set-option -g @x "a \\; b" \; send-keys -M""",
        )
        val fullScreenWithoutMouse = "#{&&:#{alternate_on},#{==:#{mouse_any_flag}#{pane_in_mode},00}}"
        assertEquals(
            listOf(
                """bind-key    -T tailterm MouseDown1Pane  select-pane -t = \; send-keys -M""",
                """bind-key -r -T tailterm WheelUpPane     set-option -g @x "a \\; b" \; send-keys -M""",
                "bind-key -T tailterm WheelUpPane if-shell -F -t = \"$fullScreenWithoutMouse\" " +
                    """{ send-keys -t = -N 3 Up } { set-option -g @x "a \\; b" ; send-keys -M }""",
                "bind-key -T tailterm WheelDownPane if-shell -F -t = \"$fullScreenWithoutMouse\" " +
                    "{ send-keys -t = -N 3 Down } { send-keys -M }",
            ),
            run.bound,
        )
        assertEquals("set-option -t =mobile: key-table tailterm", run.changes.last { "wait-for" !in it })
        // `root` serves the Machine's other sessions too.
        assertFalse(run.changes.toString(), run.changes.any { "-T root" in it })
    }

    @Test
    fun bindingsWrittenOnSeveralLinesAreGivenBackToTmuxOnSeveralLines() {
        // tmux 3.3 and later list the line break between two commands as `\;\;`, or `;;` inside
        // braces, and refuse to read either.
        val run = setUpTheWheel(
            """bind-key -r -T root M-x a \;\; b \; c""",
            """bind-key    -T root M-y if-shell -F 1 { a ;; b }""",
            """bind-key    -T root WheelUpPane a \;\; b""",
        )
        val given = run.bound.joinToString("\n")
        assertTrue(given, "bind-key -r -T tailterm M-x { a\nb ; c }\n" in given)
        assertTrue(given, "bind-key    -T tailterm M-y if-shell -F 1 { a\nb }\n" in given)
        assertTrue(given, "{ send-keys -t = -N 3 Up } { a\nb }\n" in given)
        assertTrue("set-option -t =mobile: key-table tailterm" in run.changes)
    }

    @Test
    fun theSessionKeepsTheMachinesKeysWhenTmuxCannotCopyThem() {
        val run = setUpTheWheel("bind-key    -T root M-x display-message a", readsCommands = false)
        assertFalse("set-option -t =mobile: key-table tailterm" in run.changes)
    }

    private fun sentCommand(loginUser: String = "alex"): String = runBlocking {
        val session = connector.open(Machine(server.host, loginUser, autoTmux = true))
        val events = EventProbe(session, this)
        try {
            while (true) {
                when (val event = events.nextAny()) {
                    is SessionEvent.HostKeyReceived -> session.acceptHostKey()
                    is SessionEvent.Connected -> break
                    else -> throw AssertionError("Unexpected $event")
                }
            }
            val terminal = server.awaitShell()
            assertEquals("xterm-256color", terminal.terminalType)
            checkNotNull(terminal.command)
        } finally {
            session.close()
            events.cancel()
        }
    }

    /** The arguments tmux gets when the Machine's shell runs [command]. */
    private fun tmuxArguments(command: String): List<String> {
        val output = run(command, tmux = "printf '%s\\0' \"$@\"")
        return output.removeSuffix("\u0000").split('\u0000')
    }

    /** The lines of bindings the set-up gave tmux, and every other change it asked of it, in order. */
    private class WheelSetUp(val bound: List<String>, val changes: List<String>)

    /**
     * Runs what the Session leaves to tmux's `run-shell`, with a tmux whose `root` table lists
     * [root], and whose `tailterm` table lists the same afterwards if it [readsCommands].
     */
    private fun setUpTheWheel(vararg root: String, readsCommands: Boolean = true): WheelSetUp {
        val files = listOf("root", "given", "changes").associateWith { File(machineFiles, it) }
        files.values.forEach { it.writeText("") }
        files.getValue("root").writeText(root.joinToString("\n", postfix = "\n"))
        // `run-shell` reads `##` as `#`.
        val job = tmuxArguments(sentCommand()).last().replace("##", "#")
        val output = run(
            job,
            tmux = """
                case "$*" in
                  "show-options -gv key-table") echo root ;;
                  "list-keys -T root") cat root ;;
                  "list-keys -T tailterm") ${if (readsCommands) "sed 's/-T root/-T tailterm/' root" else ":"} ;;
                  "source-file -") cat >> given ;;
                  *) echo "$*" >> changes ;;
                esac
            """.trimIndent(),
        )
        assertEquals("tmux shows on the screen whatever the job prints", "", output)
        return WheelSetUp(files.getValue("given").readLines(), files.getValue("changes").readLines())
    }

    /** What [command] prints when run by a shell of the Machine that finds [tmux] as its tmux; it must end with 0. */
    private fun run(command: String, tmux: String): String {
        File(machineFiles, "tmux").apply { writeText("#!/bin/sh\n$tmux\n") }.setExecutable(true)
        val shell = ProcessBuilder("/bin/sh", "-c", command).directory(machineFiles).redirectErrorStream(true)
        shell.environment()["PATH"] = "$machineFiles:/usr/bin:/bin"
        val process = shell.start()
        val output = process.inputStream.readBytes().decodeToString()
        assertTrue(process.waitFor(10, TimeUnit.SECONDS))
        assertEquals(output, 0, process.exitValue())
        return output
    }
}
