package tech.intrador.tailterm.files

import java.io.File
import java.io.IOException
import java.nio.file.AccessDeniedException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.attribute.FileTime
import java.nio.file.attribute.PosixFilePermissions
import java.security.MessageDigest
import java.time.Instant
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.apache.sshd.server.session.ServerSession
import org.apache.sshd.sftp.server.AbstractSftpEventListenerAdapter
import org.apache.sshd.sftp.server.FileHandle
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.session.FakeTailnet

/** Reading and saving text files through Remote files, against the fake server's SFTP folder. */
class TextEditingTest {
    @get:Rule
    val temporary = TemporaryFolder()

    private lateinit var root: File
    private val servers = mutableListOf<FakeTailscaleSshServer>()
    private val hostKeys = InMemoryHostKeyStore()

    @Before
    fun createRoot() {
        root = temporary.newFolder("home")
    }

    @After
    fun stopServers() {
        servers.forEach { it.close() }
    }

    private fun server(): FakeTailscaleSshServer =
        FakeTailscaleSshServer(sftpRoot = root.toPath()).also { servers += it }

    private suspend fun opened(target: FakeTailscaleSshServer = server()): RemoteFiles {
        val connector = RemoteFilesConnector(
            port = target.port,
            resolver = FakeTailnet.default.resolver,
            dial = FakeTailnet.default.dial,
            hostKeys = hostKeys,
        )
        val machine = Machine(target.host, loginUser = "alex", name = "pine", hostKeys = listOf(target.hostKeyLine))
        return when (val result = connector.open(machine)) {
            is RemoteFilesOpenResult.Opened -> result.files
            else -> throw AssertionError("Expected the file browser to open, got $result")
        }
    }

    private suspend fun <T> withFiles(target: FakeTailscaleSshServer = server(), block: suspend (RemoteFiles) -> T): T {
        val files = opened(target)
        try {
            return block(files)
        } finally {
            files.close()
        }
    }

    @Test
    fun readTextReturnsAUtf8FileWithItsVersion() = runBlocking {
        val note = File(root, "notas.md")
        note.writeText("# Título\n\nção é ü 🚀\n")
        Files.setLastModifiedTime(note.toPath(), FileTime.from(Instant.ofEpochSecond(1_700_000_000)))

        val read = withFiles { it.readText("/notas.md") }

        assertEquals("# Título\n\nção é ü 🚀", read.text)
        assertEquals(versionOf(note), read.version)
        assertEquals(TextFormat(LineBreak.LF, finalNewline = true), read.format)
    }

    @Test
    fun aFileThatIsNotUtf8IsNotText() = runBlocking {
        // Latin-1 "ação", as an old editor would have saved it.
        File(root, "latin1.txt").writeBytes(byteArrayOf(0x61, 0xE7.toByte(), 0xE3.toByte(), 0x6F))

        val error = withFiles { files -> failure { files.readText("/latin1.txt") } }

        assertEquals(RemoteFilesError.NotText, error)
    }

    @Test
    fun aFileAboveOneMibIsTooLargeWithItsSize() = runBlocking {
        File(root, "big.txt").writeBytes(ByteArray(1024 * 1024 + 1) { 'a'.code.toByte() })
        File(root, "limit.txt").writeBytes(ByteArray(1024 * 1024) { 'a'.code.toByte() })

        withFiles { files ->
            assertEquals(RemoteFilesError.TooLarge(1_048_577), failure { files.readText("/big.txt") })
            assertEquals(1024 * 1024, files.readText("/limit.txt").text.length)
        }
    }

    @Test
    fun savingChecksTheEncodedSizeIncludingCrlfAndTheFinalNewline() = runBlocking {
        val note = File(root, "note.md").apply { writeText("original\r\n") }
        val target = server()
        // The accent occupies two bytes, and each of the two CRLF breaks adds two bytes.
        val atLimit = "é".repeat(TEXT_EDIT_LIMIT.toInt() / 2 - 2) + "\n"

        withFiles(target) { files ->
            val read = files.readText("/note.md")
            assertEquals(
                RemoteFilesError.TooLarge(TEXT_EDIT_LIMIT + 1),
                failure { files.saveText("/note.md", atLimit + "a", read.version, read.format, overwrite = true) },
            )
            assertEquals("original\r\n", note.readText())
            assertTrue(target.execRequests.isEmpty())
            assertEquals(listOf("note.md"), root.list()!!.toList())

            files.saveText("/note.md", atLimit, read.version, read.format)
            assertEquals(TEXT_EDIT_LIMIT, note.length())
            assertEquals(atLimit, files.readText("/note.md").text)
        }
    }

    @Test
    fun savingKeepsTheOriginalGroupWhenNewFilesInheritADifferentGroup() = runBlocking {
        val note = File(root, "note.md").apply { writeText("original\n") }
        val originalGroup = setDifferentGroup(note)

        withFiles { files ->
            val read = files.readText("/note.md")
            files.saveText("/note.md", "edited", read.version, read.format)
        }

        assertEquals("edited\n", note.readText())
        assertEquals(originalGroup, Files.getAttribute(note.toPath(), "unix:gid"))
        assertEquals("rw-r-----", permissionsOf(note))
    }

    @Test
    fun aRefusedGroupChangeLeavesTheOriginalUntouched() = runBlocking {
        val note = File(root, "note.md").apply { writeText("original\n") }
        val originalGroup = setDifferentGroup(note)
        val refusing = FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            sftpListener = object : AbstractSftpEventListenerAdapter() {
                override fun modifyingAttributes(session: ServerSession, path: Path, attrs: Map<String, *>) {
                    if ("gid" in attrs) throw AccessDeniedException(path.toString())
                }
            },
        ).also { servers += it }

        withFiles(refusing) { files ->
            val read = files.readText("/note.md")
            assertEquals(
                RemoteFilesError.PermissionDenied,
                failure { files.saveText("/note.md", "edited", read.version, read.format) },
            )
        }

        assertEquals("original\n", note.readText())
        assertEquals(originalGroup, Files.getAttribute(note.toPath(), "unix:gid"))
        assertTrue(refusing.execRequests.isEmpty())
        assertEquals(listOf("note.md"), root.list()!!.toList())
    }

    @Test
    fun savingReplacesTheFileWithMvOnTheSameConnectionAndKeepsItsPermissions() = runBlocking {
        val script = File(root, "deploy.txt").apply { writeText("echo old\n") }
        val secret = File(root, "secret.md").apply { writeText("token: old\n") }
        Files.setPosixFilePermissions(script.toPath(), PosixFilePermissions.fromString("rwxr-xr-x"))
        Files.setPosixFilePermissions(secret.toPath(), PosixFilePermissions.fromString("rw-------"))
        val target = server()

        val versions = withFiles(target) { files ->
            listOf("/deploy.txt" to "echo new", "/secret.md" to "token: new").map { (path, text) ->
                val read = files.readText(path)
                files.saveText(path, text, read.version, read.format)
            }
        }

        assertEquals("echo new\n", script.readText())
        assertEquals("token: new\n", secret.readText())
        assertEquals("rwxr-xr-x", permissionsOf(script))
        assertEquals("rw-------", permissionsOf(secret))
        assertEquals(listOf(versionOf(script), versionOf(secret)), versions)
        assertEquals(listOf("deploy.txt", "secret.md"), root.list()!!.sorted())
        val connection = target.sftpConnections.single()
        val moves = target.execRequests
        assertEquals(2, moves.size)
        assertTrue(moves.all { it.connection == connection && it.command.startsWith("sh -c ") })
    }

    @Test
    fun overlappingSavesStageTheirOwnText() = runBlocking {
        val note = File(root, "note.md").apply { writeText("original\n") }
        val firstStaged = CompletableDeferred<Unit>()
        val secondWriting = CompletableDeferred<Unit>()
        val firstMayReplace = CountDownLatch(1)
        val secondMayWrite = CountDownLatch(1)
        val target = FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            sftpListener = object : AbstractSftpEventListenerAdapter() {
                override fun writing(
                    session: ServerSession,
                    remoteHandle: String,
                    localHandle: FileHandle,
                    offset: Long,
                    data: ByteArray,
                    dataOffset: Int,
                    dataLen: Int,
                ) {
                    if (offset > 0 && secondWriting.complete(Unit)) {
                        check(secondMayWrite.await(10, TimeUnit.SECONDS)) { "Timed out waiting to finish the write" }
                    }
                }
            },
            dropBeforeExec = { command ->
                if (command.startsWith("sh -c ") && firstStaged.complete(Unit)) {
                    check(firstMayReplace.await(10, TimeUnit.SECONDS)) { "Timed out waiting to replace the file" }
                }
                false
            },
        ).also { servers += it }
        val secondText = "second save".repeat(10_000)

        withFiles(target) { first ->
            withFiles(target) { second ->
                val read = first.readText("/note.md")
                val firstSave = async { first.saveText("/note.md", "first save", read.version, read.format) }
                try {
                    withTimeout(5_000) { firstStaged.await() }
                    val secondSave = async {
                        second.saveText("/note.md", secondText, read.version, read.format, overwrite = true)
                    }
                    withTimeout(5_000) { secondWriting.await() }
                    assertEquals("original\n", note.readText())
                    firstMayReplace.countDown()
                    withTimeout(5_000) { firstSave.await() }
                    assertEquals("first save\n", note.readText())
                    secondMayWrite.countDown()
                    withTimeout(5_000) { secondSave.await() }
                    assertEquals("$secondText\n", note.readText())
                } finally {
                    firstMayReplace.countDown()
                    secondMayWrite.countDown()
                }
            }
        }
        assertEquals(listOf("note.md"), root.list()!!.toList())
    }

    @Test
    fun twoOrdinarySavesFromTheSameVersionOnlyPublishOneEdit() = runBlocking {
        val originalText = "edição\r\n"
        val note = File(root, "note.md").apply { writeText(originalText) }
        val alias = Files.createSymbolicLink(root.toPath().resolve("alias.md"), Path.of("note.md"))
        val bothReady = CompletableDeferred<Unit>()
        val readyToReplace = CountDownLatch(2)
        val mayReplace = CountDownLatch(1)
        val target = FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            dropBeforeExec = { command ->
                if (command.startsWith("sh -c ")) {
                    readyToReplace.countDown()
                    if (readyToReplace.count == 0L) bothReady.complete(Unit)
                    check(mayReplace.await(10, TimeUnit.SECONDS)) { "Timed out waiting to let the saves replace" }
                }
                false
            },
            // Model a mkdir that reports success when another save just created the directory.
            // Hold the first move until the other save either also reaches mv or waits for the lock.
            saveShellSetup = """
                events="${'$'}FAKE_ROOT/.."
                await_event() {
                    remaining=300
                    until [ -e "${'$'}events/${'$'}1" ]; do
                        [ "${'$'}remaining" -gt 0 ] || return 1
                        remaining=${'$'}((remaining - 1))
                        command sleep 0.01
                    done
                }
                mkdir() {
                    for directory do :; done
                    command mkdir "${'$'}@" || [ -d "${'$'}directory" ]
                }
                mv() {
                    if (set -C; : > "${'$'}events/first-move") 2>/dev/null; then
                        await_event contender || return 1
                    else
                        : > "${'$'}events/contender"
                    fi
                    command mv "${'$'}@" && printf 'replaced\n' >> "${'$'}events/replacements"
                }
                sleep() {
                    : > "${'$'}events/contender"
                    command sleep "${'$'}@"
                }
            """.trimIndent(),
        ).also { servers += it }

        withFiles(target) { first ->
            withFiles(target) { second ->
                val firstRead = first.readText("/note.md")
                val secondRead = second.readText("/alias.md")
                assertEquals(firstRead.version, secondRead.version)
                val firstText = "opções"
                val secondText = "função"
                val firstSave = async {
                    runCatching { first.saveText("/note.md", firstText, firstRead.version, firstRead.format) }
                }
                val secondSave = async {
                    runCatching { second.saveText("/alias.md", secondText, secondRead.version, secondRead.format) }
                }
                try {
                    withTimeout(5_000) { bothReady.await() }
                    assertArrayEquals(originalText.encodeToByteArray(), note.readBytes())
                    mayReplace.countDown()
                    val firstResult = withTimeout(5_000) { firstSave.await() }
                    val secondResult = withTimeout(5_000) { secondSave.await() }
                    val results = listOf(firstResult, secondResult)
                    val replacements = File(temporary.root, "replacements").readLines()
                    assertEquals("Save results: $results", listOf("replaced"), replacements)
                    assertEquals("Save results: $results", 1, results.count { it.isFailure })
                    val loser = results.single { it.isFailure }.exceptionOrNull() as RemoteFilesException
                    assertEquals(RemoteFilesError.Conflict, loser.error)
                    val winner = if (firstResult.isSuccess) firstText else secondText
                    assertArrayEquals("$winner\r\n".encodeToByteArray(), note.readBytes())
                    assertEquals(versionOf(note), results.single { it.isSuccess }.getOrThrow())
                } finally {
                    mayReplace.countDown()
                }
            }
        }
        assertEquals(Path.of("note.md"), Files.readSymbolicLink(alias))
        assertEquals(listOf("alias.md", "note.md"), root.list()!!.sorted())
    }

    @Test
    fun aSaveLeavesAnExistingLockAndTheOriginalAlone() = runBlocking {
        val note = File(root, "note.md").apply { writeText("original\n") }
        val lock = File(root, ".tailterm-save-lock")
        val target = FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            saveShellSetup = """
                sleep() { :; }
                # If an implementation follows a dangling link, do not replace the original.
                mv() { return 1; }
            """.trimIndent(),
        ).also { servers += it }

        withFiles(target) { files ->
            val read = files.readText("/note.md")
            // Older clients use a directory at the same path.
            Files.createDirectory(lock.toPath())
            assertEquals(RemoteFilesError.Failure("Cannot acquire the save lock"), failure {
                files.saveText("/note.md", "mine", read.version, read.format)
            })
            assertTrue(lock.isDirectory)
            assertEquals("original\n", note.readText())
            Files.delete(lock.toPath())

            lock.writeText("existing lock\n")
            assertEquals(RemoteFilesError.Failure("Cannot acquire the save lock"), failure {
                files.saveText("/note.md", "mine", read.version, read.format, overwrite = true)
            })
            assertEquals("existing lock\n", lock.readText())
            assertEquals("original\n", note.readText())
            Files.delete(lock.toPath())

            val missing = Path.of("missing")
            Files.createSymbolicLink(lock.toPath(), missing)
            assertEquals(RemoteFilesError.Failure("Cannot acquire the save lock"), failure {
                files.saveText("/note.md", "mine", read.version, read.format)
            })
            assertEquals(missing, Files.readSymbolicLink(lock.toPath()))
            assertTrue(Files.notExists(root.toPath().resolve(missing)))
            assertEquals("original\n", note.readText())
        }
        assertEquals(listOf(".tailterm-save-lock", "note.md"), root.list()!!.sorted())
    }

    @Test
    fun savingAFileWhoseContentChangedOnTheMachineIsAConflictAndLeavesItAlone() = runBlocking {
        val note = File(root, "note.md").apply { writeText("original\n") }
        val target = server()

        withFiles(target) { files ->
            val read = files.readText("/note.md")
            note.writeText("changed on the Machine\n")

            val error = failure { files.saveText("/note.md", "mine", read.version, read.format) }

            assertEquals(RemoteFilesError.Conflict, error)
        }
        assertEquals("changed on the Machine\n", note.readText())
        assertEquals(listOf("note.md"), root.list()!!.sorted())
        assertEquals(1, target.execRequests.size)
    }

    @Test
    fun savingDetectsChangedBytesEvenWhenSizeAndModificationTimeAreUnchanged() = runBlocking {
        val note = File(root, "note.md").apply { writeText("before\n") }
        val modifiedAt = FileTime.from(Instant.ofEpochSecond(1_700_000_000))
        Files.setLastModifiedTime(note.toPath(), modifiedAt)

        withFiles { files ->
            val read = files.readText("/note.md")
            note.writeText("edited\n")
            Files.setLastModifiedTime(note.toPath(), modifiedAt)
            assertEquals(RemoteFilesError.Conflict, failure {
                files.saveText("/note.md", "mine", read.version, read.format)
            })
        }
        assertEquals("edited\n", note.readText())
        assertEquals(listOf("note.md"), root.list()!!.toList())
    }

    @Test
    fun savingAFileWhoseModificationTimeChangedOnTheMachineIsAConflict() = runBlocking {
        val note = File(root, "note.md").apply { writeText("original\n") }
        Files.setLastModifiedTime(note.toPath(), FileTime.from(Instant.ofEpochSecond(1_700_000_000)))
        val target = server()

        withFiles(target) { files ->
            val read = files.readText("/note.md")
            Files.setLastModifiedTime(note.toPath(), FileTime.from(Instant.ofEpochSecond(1_700_000_100)))

            val error = failure { files.saveText("/note.md", "mine", read.version, read.format) }

            assertEquals(RemoteFilesError.Conflict, error)
        }
        assertEquals("original\n", note.readText())
        assertEquals(listOf("note.md"), root.list()!!.sorted())
    }

    @Test
    fun savingAFileUnchangedOnTheMachineSinceItWasReadSucceeds() = runBlocking {
        val note = File(root, "note.md").apply { writeText("original\n") }
        Files.setLastModifiedTime(note.toPath(), FileTime.from(Instant.ofEpochSecond(1_700_000_000)))

        withFiles { files ->
            val read = files.readText("/note.md")

            val version = files.saveText("/note.md", "edited", read.version, read.format)

            assertEquals(versionOf(note), version)
        }
        assertEquals("edited\n", note.readText())
        assertEquals(listOf("note.md"), root.list()!!.sorted())
    }

    @Test
    fun savingAnUnchangedFileWithAPreEpochModificationTimeSucceeds() = runBlocking {
        val note = File(root, "note.md").apply { writeText("original\n") }
        Files.setLastModifiedTime(note.toPath(), FileTime.from(Instant.ofEpochSecond(-1)))
        Assume.assumeTrue(Files.getLastModifiedTime(note.toPath()).toInstant().epochSecond == -1L)

        withFiles { files ->
            val read = files.readText("/note.md")
            files.saveText("/note.md", "edited", read.version, read.format)
        }

        assertEquals("edited\n", note.readText())
    }

    @Test
    fun overwritingAfterAConflictReplacesTheChangedFile() = runBlocking {
        val note = File(root, "note.md").apply { writeText("original\n") }

        withFiles { files ->
            val read = files.readText("/note.md")
            note.writeText("changed on the Machine\n")
            assertEquals(
                RemoteFilesError.Conflict,
                failure { files.saveText("/note.md", "mine", read.version, read.format) },
            )

            val version = files.saveText(
                "/note.md",
                "mine",
                read.version,
                read.format,
                overwrite = true,
            )

            assertEquals(versionOf(note), version)
        }
        assertEquals("mine\n", note.readText())
        assertEquals(listOf("note.md"), root.list()!!.sorted())
    }

    @Test
    fun savingKeepsLfOrCrlfAndThePresenceOrAbsenceOfTheFinalNewline() = runBlocking {
        // The editor shows `\n` breaks without the final one; a typed line is appended as `\n`.
        val cases = listOf(
            Triple("lf.txt", "um\ndois\n", "um\ndois\ntrês\n"),
            Triple("lf-no-final.txt", "um\ndois", "um\ndois\ntrês"),
            Triple("crlf.md", "um\r\ndois\r\n", "um\r\ndois\r\ntrês\r\n"),
            Triple("crlf-no-final.md", "um\r\ndois", "um\r\ndois\r\ntrês"),
            Triple("empty-last-line.txt", "um\n\n", "um\n\ntrês\n"),
        )
        for ((name, content, _) in cases) File(root, name).writeText(content)

        withFiles { files ->
            for ((name, _, _) in cases) {
                val read = files.readText("/$name")
                files.saveText("/$name", read.text + "\ntrês", read.version, read.format)
            }
        }

        for ((name, _, saved) in cases) assertEquals(name, saved, File(root, name).readText())
    }

    @Test
    fun theEditorSeesLfBreaksWithoutTheFinalOne() = runBlocking {
        File(root, "crlf.md").writeText("um\r\ndois\r\n")
        File(root, "none.txt").writeText("")

        withFiles { files ->
            val crlf = files.readText("/crlf.md")
            assertEquals("um\ndois", crlf.text)
            assertEquals(TextFormat(LineBreak.CRLF, finalNewline = true), crlf.format)
            val none = files.readText("/none.txt")
            assertEquals("", none.text)
            assertEquals(TextFormat(LineBreak.LF, finalNewline = false), none.format)
        }
    }

    @Test
    fun aCarriageReturnJustBeforeACrlfBreakSurvivesAReadAndSave() = runBlocking {
        val content = "um\r\r\ndois\r\ntrês\r\r\n"
        val note = File(root, "cr.md").apply { writeText(content) }

        withFiles { files ->
            val read = files.readText("/cr.md")
            files.saveText("/cr.md", read.text, read.version, read.format)
        }

        assertEquals(content, note.readText())
    }

    @Test
    fun aFileMixingLineEndingsIsSavedWithItsFirstStyle() = runBlocking {
        File(root, "crlf-first.txt").writeText("a\r\nb\nc\r\n")
        File(root, "lf-first.txt").writeText("a\nb\r\nc")

        withFiles { files ->
            for (name in listOf("crlf-first.txt", "lf-first.txt")) {
                val read = files.readText("/$name")
                files.saveText("/$name", read.text, read.version, read.format)
            }
        }

        assertEquals("a\r\nb\r\nc\r\n", File(root, "crlf-first.txt").readText())
        assertEquals("a\nb\nc", File(root, "lf-first.txt").readText())
    }

    @Test
    fun fileNamesReachTheShellLiterally() = runBlocking {
        val folder = File(root, "it's a \"dir\"").apply { mkdir() }
        val names = listOf(
            "with space.md",
            "it's.txt",
            "\"double\".md",
            "-leading-dash.txt",
            "--.md",
            "line\nbreak.txt",
            "back\\slash.md",
            "\$HOME.txt",
            "`touch pwned`.md",
            "\$(touch pwned).txt",
            "semi; touch pwned.md",
            "*.txt",
        )
        for (name in names) File(folder, name).writeText("old $name\n")

        withFiles { files ->
            for (name in names) {
                val path = "/${folder.name}/$name"
                val read = files.readText(path)
                files.saveText(path, "new $name", read.version, read.format)
            }
        }

        for (name in names) assertEquals(name, "new $name\n", File(folder, name).readText())
        assertEquals(names.sorted(), folder.list()!!.sorted())
        assertEquals(listOf("home"), temporary.root.list()!!.toList())
        assertEquals(listOf(folder.name), root.list()!!.toList())
    }

    @Test
    fun aSymbolicLinkIsSavedThroughToItsFile() = runBlocking {
        val notes = File(root, "notes").apply { mkdir() }
        val real = File(notes, "real.md").apply { writeText("old\n") }
        Files.createSymbolicLink(root.toPath().resolve("link.md"), Path.of("notes/real.md"))

        withFiles { files ->
            val read = files.readText("/link.md")
            files.saveText("/link.md", "new", read.version, read.format)
        }

        assertEquals("new\n", real.readText())
        assertTrue(Files.isSymbolicLink(root.toPath().resolve("link.md")))
        assertEquals(listOf("real.md"), notes.list()!!.toList())
    }

    @Test
    fun aFileTheLoginUserCannotReadIsPermissionDenied() = runBlocking {
        assumeNotRoot()
        val locked = File(root, "locked.md").apply { writeText("secret\n") }
        Files.setPosixFilePermissions(locked.toPath(), emptySet())

        val error = withFiles { files -> failure { files.readText("/locked.md") } }

        assertEquals(RemoteFilesError.PermissionDenied, error)
    }

    @Test
    fun aSaveIntoAFolderTheLoginUserCannotWriteIsPermissionDeniedAndLeavesTheOriginal() = runBlocking {
        assumeNotRoot()
        val folder = File(root, "shared").apply { mkdir() }
        val note = File(folder, "note.md").apply { writeText("original\n") }
        Files.setPosixFilePermissions(folder.toPath(), PosixFilePermissions.fromString("r-xr-xr-x"))
        try {
            val error = withFiles { files ->
                val read = files.readText("/shared/note.md")
                failure { files.saveText("/shared/note.md", "changed", read.version, read.format) }
            }

            assertEquals(RemoteFilesError.PermissionDenied, error)
            assertEquals("original\n", note.readText())
            assertEquals(listOf("note.md"), folder.list()!!.toList())
        } finally {
            Files.setPosixFilePermissions(folder.toPath(), PosixFilePermissions.fromString("rwxr-xr-x"))
        }
    }

    @Test
    fun aReadOnlyFileIsNotReplacedEvenInAWritableFolder() = runBlocking {
        assumeNotRoot()
        val note = File(root, "readonly.md").apply { writeText("original\n") }
        Files.setPosixFilePermissions(note.toPath(), PosixFilePermissions.fromString("r--r--r--"))

        val error = withFiles { files ->
            val read = files.readText("/readonly.md")
            failure { files.saveText("/readonly.md", "changed", read.version, read.format) }
        }

        assertEquals(RemoteFilesError.PermissionDenied, error)
        assertEquals("original\n", note.readText())
        assertEquals(listOf("readonly.md"), root.list()!!.toList())
    }

    @Test
    fun aConnectionDroppedWhileTheTemporaryFileIsWrittenLeavesTheOriginalWhole() = runBlocking {
        val original = "linha original\n".repeat(10_000)
        val note = File(root, "big.md").apply { writeText(original) }
        val dropping = FakeTailscaleSshServer(sftpRoot = root.toPath(), sftpListener = DropOnSecondChunk())
            .also { servers += it }

        val error = withFiles(dropping) { files ->
            val read = files.readText("/big.md")
            failure { files.saveText("/big.md", read.text.uppercase(), read.version, read.format) }
        }

        assertTrue("Expected Disconnected, got $error", error is RemoteFilesError.Disconnected)
        assertEquals(original, note.readText())
        // The connection was gone before the partial temporary file could be removed.
        assertEquals(2, root.list()!!.size)
    }

    @Test
    fun aConnectionDroppedJustBeforeTheReplaceLeavesTheOriginalWhole() = runBlocking {
        val note = File(root, "note.md").apply { writeText("original\n") }
        val dropped = AtomicBoolean(false)
        val dropping = FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            dropBeforeExec = { it.startsWith("sh -c ") && dropped.compareAndSet(false, true) },
        ).also { servers += it }

        val error = withFiles(dropping) { files ->
            val read = files.readText("/note.md")
            failure { files.saveText("/note.md", "changed", read.version, read.format) }
        }

        assertTrue("Expected Disconnected, got $error", error is RemoteFilesError.Disconnected)
        assertTrue(dropped.get())
        assertEquals("original\n", note.readText())
    }

    @Test
    fun aReplaceTheMachineRefusesToRunWhileTheConnectionLastsIsAFailedSave() = runBlocking {
        val note = File(root, "note.md").apply { writeText("original\n") }
        val refusing = FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            refuseExec = { it.startsWith("sh -c ") },
        ).also { servers += it }

        withFiles(refusing) { files ->
            val read = files.readText("/note.md")

            val error = failure { files.saveText("/note.md", "changed", read.version, read.format) }

            assertTrue("Expected a failure, got $error", error is RemoteFilesError.Failure)
            assertTrue("Expected the refusal in $error", (error as RemoteFilesError.Failure).detail!!.contains("refused"))
            // The connection is still usable after the refusal.
            assertEquals("original", files.readText("/note.md").text)
        }
        assertEquals(1, refusing.execRequests.count { it.command.startsWith("sh -c ") })
        assertEquals("original\n", note.readText())
        assertEquals(listOf("note.md"), root.list()!!.toList())
    }

    @Test
    fun aLaterSaveDoesNotTouchATemporaryFileLeftByADroppedConnection() = runBlocking {
        val note = File(root, "note.md").apply { writeText("original\n") }
        val dropped = AtomicBoolean(false)
        val dropping = FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            dropBeforeExec = { it.startsWith("sh -c ") && dropped.compareAndSet(false, true) },
        ).also { servers += it }
        withFiles(dropping) { files ->
            val read = files.readText("/note.md")
            failure { files.saveText("/note.md", "lost", read.version, read.format) }
        }
        val leftovers = root.list()!!.filter { it != "note.md" }
        assertEquals(1, leftovers.size)
        val leftover = File(root, leftovers.single())
        assertTrue("A leftover must be hidden: $leftovers", leftover.isHidden)
        val abandonedText = leftover.readText()

        withFiles(dropping) { files ->
            val read = files.readText("/note.md")
            files.saveText("/note.md", "saved", read.version, read.format)
        }

        assertEquals("saved\n", note.readText())
        assertEquals(abandonedText, leftover.readText())
        assertEquals(listOf(leftover.name, "note.md"), root.list()!!.sorted())
    }

    @Test
    fun aFailureWhileTheConnectionLastsRemovesTheTemporaryFile() = runBlocking {
        val note = File(root, "note.md").apply { writeText("original\n") }
        val refusing = FakeTailscaleSshServer(sftpRoot = root.toPath(), sftpListener = RefuseSetstat())
            .also { servers += it }

        val error = withFiles(refusing) { files ->
            val read = files.readText("/note.md")
            failure { files.saveText("/note.md", "changed", read.version, read.format) }
        }

        assertTrue("Expected a failure, got $error", error !is RemoteFilesError.Disconnected)
        assertEquals("original\n", note.readText())
        assertEquals(listOf("note.md"), root.list()!!.toList())
    }

    /** Drops the connection as the second chunk of a temporary file arrives, before it is written. */
    private class DropOnSecondChunk : AbstractSftpEventListenerAdapter() {
        override fun writing(
            session: ServerSession,
            remoteHandle: String,
            localHandle: FileHandle,
            offset: Long,
            data: ByteArray,
            dataOffset: Int,
            dataLen: Int,
        ) {
            if (offset > 0 && localHandle.file.fileName.toString().startsWith(".")) {
                session.ioSession.close(true)
                throw IOException("connection dropped")
            }
        }
    }

    /** Refuses the final permission change after the staged file was written. */
    private class RefuseSetstat : AbstractSftpEventListenerAdapter() {
        override fun modifyingAttributes(session: ServerSession, path: Path, attrs: Map<String, *>) {
            if (Files.size(path) > 0L) throw AccessDeniedException(path.toString())
        }
    }

    private fun setDifferentGroup(file: File): Int {
        val inherited = Files.getAttribute(file.toPath(), "unix:gid") as Int
        val groups = ProcessBuilder("id", "-G").start().inputStream.bufferedReader().use { it.readText() }
        val otherGroup = groups.trim().split(Regex("\\s+")).mapNotNull(String::toIntOrNull)
            .firstOrNull { it != inherited }
        Assume.assumeTrue("The Login user needs a second group for this test", otherGroup != null)
        Files.setPosixFilePermissions(file.toPath(), PosixFilePermissions.fromString("rw-r-----"))
        Files.setAttribute(file.toPath(), "unix:gid", otherGroup)
        return checkNotNull(otherGroup)
    }

    private fun assumeNotRoot() = Assume.assumeFalse(System.getProperty("user.name") == "root")

    private fun permissionsOf(file: File) = PosixFilePermissions.toString(Files.getPosixFilePermissions(file.toPath()))

    private fun versionOf(file: File) = FileVersion(
        file.length(),
        Instant.ofEpochSecond(Files.getLastModifiedTime(file.toPath()).toInstant().epochSecond),
        MessageDigest.getInstance("SHA-256").digest(file.readBytes()).joinToString("") { "%02x".format(it) },
    )

    private suspend fun failure(block: suspend () -> Unit): RemoteFilesError {
        try {
            block()
        } catch (e: RemoteFilesException) {
            return e.error
        }
        throw AssertionError("Expected a RemoteFilesException")
    }
}
