package tech.intrador.tailterm.files

import java.io.File
import java.nio.file.Files
import java.nio.file.Path
import kotlinx.coroutines.runBlocking
import org.connectbot.sshlib.SftpClient
import org.connectbot.sshlib.SftpDirectoryEntry
import org.connectbot.sshlib.SftpResult
import org.connectbot.sshlib.SftpStatusCode
import org.connectbot.sshlib.transport.TransportException
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.session.FakeTailnet

/**
 * The listing's order and its link entries through the Remote files seam, against the fake
 * server's SFTP folder: the one rule every listing sorts by, and what a link carries about
 * where it points.
 */
class RemoteFilesListingTest {
    @get:Rule
    val temporary = TemporaryFolder()

    private lateinit var root: File
    private lateinit var server: FakeTailscaleSshServer
    private val hostKeys = InMemoryHostKeyStore()

    /** SFTP paths the server answers STAT and LSTAT for with permission denied, as a real server does. */
    private val statDeniedPaths = java.util.concurrent.CopyOnWriteArraySet<String>()

    /** SFTP paths the server refuses STAT (following links) for, while LSTAT still answers. */
    private val followingStatDeniedPaths = java.util.concurrent.CopyOnWriteArraySet<String>()

    /** SFTP paths the server refuses LSTAT for, while STAT and READLINK still answer. */
    private val linkStatDeniedPaths = java.util.concurrent.CopyOnWriteArraySet<String>()

    @Before
    fun startServer() {
        root = temporary.newFolder("home")
        server = FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            acceptedUsers = setOf("alex", "macuser"),
            sftpStatDenied = { it in statDeniedPaths },
            sftpFollowingStatDenied = { it in followingStatDeniedPaths },
            sftpLinkStatDenied = { it in linkStatDeniedPaths },
        )
    }

    @After
    fun stopServer() {
        server.close()
    }

    private suspend fun opened(wrapSftp: ((SftpClient) -> SftpClient)? = null): RemoteFiles {
        val connector = RemoteFilesConnector(
            port = server.port,
            resolver = FakeTailnet.default.resolver,
            dial = FakeTailnet.default.dial,
            hostKeys = hostKeys,
            wrapSftp = wrapSftp,
        )
        val machine = Machine(server.host, loginUser = "alex", name = "pine", hostKeys = listOf(server.hostKeyLine))
        return when (val result = connector.open(machine)) {
            is RemoteFilesOpenResult.Opened -> result.files
            else -> throw AssertionError("Expected the file browser to open, got $result")
        }
    }

    /**
     * Remote files whose SFTP listing of a folder answers [folders]' names for it, in that order.
     * Names that differ only in case or in Unicode form are two files on a Machine but one on a
     * developer's Mac, so these tests hand the names over instead of creating the files.
     */
    private suspend fun openedListing(folders: Map<String, List<String>>): RemoteFiles {
        File(root, "file").writeText("x")
        return opened { sftp ->
            object : SftpClient by sftp {
                override suspend fun listdir(path: String): SftpResult<List<SftpDirectoryEntry>> {
                    val attrs = (sftp.lstat("/file") as SftpResult.Success).value
                    return SftpResult.Success(folders.getValue(path).map { SftpDirectoryEntry(it, it, attrs) })
                }
            }
        }
    }

    @Test
    fun numbersInNamesAreOrderedByValue() = runBlocking {
        File(root, "1.txt").writeText("1")
        File(root, "2.txt").writeText("2")
        File(root, "10.txt").writeText("10")
        File(root, "arquivo10.md").writeText("10")
        File(root, "arquivo2.md").writeText("2")
        val files = opened()
        try {
            val names = files.list("/").map { it.name }

            assertEquals(
                listOf("1.txt", "2.txt", "10.txt", "arquivo2.md", "arquivo10.md"),
                names,
            )
        } finally {
            files.close()
        }
    }

    @Test
    fun accentedAndCapitalizedNamesSortByTheirBaseLetters() = runBlocking {
        File(root, "ábaco.txt").writeText("a")
        File(root, "Abacate.txt").writeText("a")
        File(root, "abacaxi.txt").writeText("a")
        File(root, "Banana.txt").writeText("b")
        File(root, "cajú.txt").writeText("c")
        File(root, "cajuina.txt").writeText("c")
        val files = opened()
        try {
            val names = files.list("/").map { it.name }

            // Base letters decide, not case or accents: "ábaco" reads as "abaco", after
            // "abacate" (abaca < abaco) and "abacaxi" (abacat < abacax); "cajú" reads as "caju".
            assertEquals(
                listOf("Abacate.txt", "abacaxi.txt", "ábaco.txt", "Banana.txt", "cajú.txt", "cajuina.txt"),
                names,
            )
        } finally {
            files.close()
        }
    }

    @Test
    fun foldersStillComeFirst() = runBlocking {
        File(root, "zebra").mkdir()
        File(root, "abacate.txt").writeText("a")
        File(root, "1-pasta").mkdir()
        val files = opened()
        try {
            val names = files.list("/").map { it.name }

            assertEquals(listOf("1-pasta", "zebra", "abacate.txt"), names)
            assertTrue(files.list("/").take(2).all { it.kind == FileKind.FOLDER })
        } finally {
            files.close()
        }
    }

    @Test
    fun namesEqualUnderTheCollatorHaveAStableTotalOrder() = runBlocking {
        val files = openedListing(mapOf("/" to listOf("á.md", "a.md", "A.md")))
        try {
            val first = files.list("/").map { it.name }
            val second = files.list("/").map { it.name }

            // The collator reads these as one name; the exact text breaks the tie, so the
            // order is total and the same on every listing. Uppercase sorts before lowercase.
            assertEquals(first, second)
            assertEquals(listOf("A.md", "a.md", "á.md"), first)
        } finally {
            files.close()
        }
    }

    @Test
    fun mixedDigitPunctuationAndLetterNamesArrangeConsistently() = runBlocking {
        // The reported non-transitive triple, through the seam: punctuation, digits and letters
        // order by the pinned groups, and the same names arrange the same way twice.
        File(root, "a1").writeText("a")
        File(root, "-b").writeText("a")
        File(root, "1a").writeText("a")
        val files = opened()
        try {
            val first = files.list("/").map { it.name }
            val second = files.list("/").map { it.name }

            assertEquals(listOf("-b", "1a", "a1"), first)
            assertEquals(first, second)
        } finally {
            files.close()
        }
    }

    @Test
    fun numericPaddingTiesAndCombiningAccentsSortByExactTextDeterministically() = runBlocking {
        val names = listOf("7.txt", "07.txt", "007.txt", "cajú.txt", "caju\u0301.txt", "caju.txt", "cajuina.txt")
        val files = openedListing(mapOf("/" to names))
        try {
            val first = files.list("/").map { it.name }
            val second = files.list("/").map { it.name }

            // One value in three paddings: exact text orders them, deterministically. The
            // combining and precomposed forms of the same word sit inside the caju… range.
            assertEquals(first, second)
            assertEquals(
                listOf("007.txt", "07.txt", "7.txt", "caju.txt", "caju\u0301.txt", "cajú.txt", "cajuina.txt"),
                first,
            )
        } finally {
            files.close()
        }
    }

    @Test
    fun eachLinkCarriesItsTargetPathAsWritten() = runBlocking {
        File(root, "docs").mkdir()
        File(root, "target.txt").writeText("hello")
        Files.createSymbolicLink(root.toPath().resolve("docs-link"), Path.of("docs"))
        Files.createSymbolicLink(root.toPath().resolve("spaced link"), Path.of("docs/../target.txt"))
        Files.createSymbolicLink(root.toPath().resolve("deep-link"), Path.of("docs/nested/../../target.txt"))
        val files = opened()
        try {
            val entries = files.list("/").associateBy { it.name }

            // The target exactly as written in the link, even one that normalizes away.
            assertEquals("docs", entries.getValue("docs-link").targetPath)
            assertEquals("docs/../target.txt", entries.getValue("spaced link").targetPath)
            assertEquals("docs/nested/../../target.txt", entries.getValue("deep-link").targetPath)
            assertEquals(null, entries.getValue("docs").targetPath)
            assertEquals(null, entries.getValue("target.txt").targetPath)
        } finally {
            files.close()
        }
    }

    @Test
    fun aBrokenLinkIsMarkedBrokenAndKeepsItsTarget() = runBlocking {
        File(root, "target.txt").writeText("hello")
        Files.createSymbolicLink(root.toPath().resolve("file-link"), Path.of("target.txt"))
        Files.createSymbolicLink(root.toPath().resolve("broken"), Path.of("missing"))
        val files = opened()
        try {
            val entries = files.list("/").associateBy { it.name }

            val broken = entries.getValue("broken")
            assertEquals(FileKind.LINK, broken.kind)
            assertEquals(true, broken.targetBroken)
            assertEquals(LinkTargetState.MISSING, broken.targetState)
            assertEquals("missing", broken.targetPath)
            assertEquals(null, broken.targetKind)

            val healthy = entries.getValue("file-link")
            assertEquals(false, healthy.targetBroken)
            assertEquals(LinkTargetState.RESOLVED, healthy.targetState)
            assertEquals("target.txt", healthy.targetPath)
            assertEquals(FileKind.FILE, healthy.targetKind)

            assertEquals(false, entries.getValue("target.txt").targetBroken)
            assertEquals(null, entries.getValue("target.txt").targetState)
        } finally {
            files.close()
        }
    }

    @Test
    fun theOrderIsTheSameForEveryPermutationOfTheSameFiles() = runBlocking {
        // The one order a listing sorts by cannot depend on what else is in the folder or on
        // creation order: the same names arrange the same way whatever permutation they arrive
        // in. A comparator that is not transitive — the reported a1/-b/1a cycle — betrays
        // itself exactly here, because TimSort then answers by input order.
        val corpus = listOf(
            "a1", "-b", "1a", "2.txt", "10.txt", "007.md", "07.md", "7.md",
            "á.md", "a.md", "A.md", "1", "-", "--",
        )
        val permutations = listOf(
            corpus,
            corpus.reversed(),
            corpus.drop(5) + corpus.take(5),
            corpus.sortedBy { it.hashCode() },
        )
        val folders = permutations.withIndex().associate { (index, names) -> "/perm$index" to names }
        val files = openedListing(folders)
        try {
            val listings = folders.keys.map { folder -> files.list(folder).map { it.name } }

            val expected = listings.first()
            for ((index, listing) in listings.withIndex()) {
                assertEquals("permutation $index arranges the same files differently", expected, listing)
            }
            // And the arrangement itself is the pinned one: punctuation first ("-" is a prefix
            // of "--", and punctuation reads before letters), then digit runs by value — a
            // trailing letter does not inflate the run, so "1a" reads before "2.txt" — with the
            // zero-padded sevens ordered by exact text, then letters, case and accents by exact
            // text, and "a1" after the ".md" files because punctuation reads before digits.
            assertEquals(
                listOf("-", "--", "-b", "1", "1a", "2.txt", "007.md", "07.md", "7.md", "10.txt", "A.md", "a.md", "á.md", "a1"),
                expected,
            )
        } finally {
            files.close()
        }
    }

    @Test
    fun digitValuesOrderByMagnitudeBeyondLongRange() = runBlocking {
        // Thirty-digit numbers overflow any integer: the value reading compares digit counts
        // and digits, never a parsed number.
        val big = "9".repeat(30)
        val bigger = "1" + "0".repeat(30)
        File(root, "$big.txt").writeText("a")
        File(root, "$bigger.txt").writeText("a")
        File(root, "1.txt").writeText("a")
        val files = opened()
        try {
            val names = files.list("/").map { it.name }

            assertEquals(listOf("1.txt", "$big.txt", "$bigger.txt"), names)
        } finally {
            files.close()
        }
    }

    @Test
    fun portugueseLettersSortWithTheirBaseLetters() = runBlocking {
        File(root, "çasa.txt").writeText("a")
        File(root, "casb.txt").writeText("a")
        File(root, "óleo.txt").writeText("a")
        File(root, "oleo.txt").writeText("a")
        File(root, "último.txt").writeText("a")
        File(root, "ultim.txt").writeText("a")
        val files = opened()
        try {
            val first = files.list("/").map { it.name }
            val second = files.list("/").map { it.name }

            // Base letters decide: ç reads as c (casa < casb), ó as o, ú as u. "oleo" and
            // "óleo" are one primary reading; exact text orders them deterministically.
            assertEquals(first, second)
            assertEquals(
                listOf("çasa.txt", "casb.txt", "oleo.txt", "óleo.txt", "ultim.txt", "último.txt"),
                first,
            )
        } finally {
            files.close()
        }
    }

    @Test
    fun aLinkChainResolvesToItsFinalTargetButKeepsTheFirstTargetPath() = runBlocking {
        File(root, "alvo.txt").writeText("hello")
        Files.createSymbolicLink(root.toPath().resolve("chain-b"), Path.of("alvo.txt"))
        Files.createSymbolicLink(root.toPath().resolve("chain-a"), Path.of("chain-b"))
        val files = opened()
        try {
            val entries = files.list("/").associateBy { it.name }
            val entry = entries.getValue("chain-a")

            // The first hop exactly as written, for the second line…
            assertEquals("chain-b", entry.targetPath)
            // …but the kind of the final target, so the icon and the tap agree.
            assertEquals(FileKind.FILE, entry.targetKind)
            assertEquals(LinkTargetState.RESOLVED, entry.targetState)
            assertEquals("/alvo.txt", entry.resolvedTargetPath)

            val middle = entries.getValue("chain-b")
            assertEquals("alvo.txt", middle.targetPath)
            assertEquals("/alvo.txt", middle.resolvedTargetPath)
        } finally {
            files.close()
        }
    }

    @Test
    fun aChainThroughNormalizationResolvesItsFinalName() = runBlocking {
        File(root, "docs").mkdir()
        File(root, "alvo.txt").writeText("hello")
        // The first hop's written text normalizes away: only the resolved path can say where it ends.
        Files.createSymbolicLink(root.toPath().resolve("roundtrip"), Path.of("docs/../alvo.txt"))
        val files = opened()
        try {
            val entry = files.list("/").associateBy { it.name }.getValue("roundtrip")

            assertEquals("docs/../alvo.txt", entry.targetPath)
            assertEquals("/alvo.txt", entry.resolvedTargetPath)
            assertEquals(LinkTargetState.RESOLVED, entry.targetState)
        } finally {
            files.close()
        }
    }

    @Test
    fun aBrokenChainIsMissingNotResolved() = runBlocking {
        Files.createSymbolicLink(root.toPath().resolve("chain-b"), Path.of("missing"))
        Files.createSymbolicLink(root.toPath().resolve("chain-a"), Path.of("chain-b"))
        val files = opened()
        try {
            val entry = files.list("/").associateBy { it.name }.getValue("chain-a")

            assertEquals(LinkTargetState.MISSING, entry.targetState)
            assertEquals(true, entry.targetBroken)
            assertEquals("chain-b", entry.targetPath)
            assertEquals(null, entry.targetKind)
        } finally {
            files.close()
        }
    }

    @Test
    fun aLinkCycleIsCyclicNotMissing() = runBlocking {
        Files.createSymbolicLink(root.toPath().resolve("cycle-x"), Path.of("cycle-y"))
        Files.createSymbolicLink(root.toPath().resolve("cycle-y"), Path.of("cycle-x"))
        val files = opened()
        try {
            val entries = files.list("/").associateBy { it.name }

            // A cycle is not a missing target: both ends exist. It never resolves to a file,
            // so the listing reads it as broken — truthfully a cycle, not a vanished target.
            assertEquals(LinkTargetState.CYCLIC, entries.getValue("cycle-x").targetState)
            assertEquals(LinkTargetState.CYCLIC, entries.getValue("cycle-y").targetState)
            assertEquals(true, entries.getValue("cycle-x").targetBroken)
        } finally {
            files.close()
        }
    }

    @Test
    fun aLinkIntoAnUnreadableFolderIsInaccessibleNotMissing() = runBlocking {
        val forbidden = File(root, "restrita")
        forbidden.mkdir()
        File(forbidden, "segredo.txt").writeText("segredo")
        Files.createSymbolicLink(root.toPath().resolve("chain"), Path.of("restrita/segredo.txt"))
        // What a Machine says when the Login user may not traverse the folder. MINA itself
        // reads attributes leniently and answers them empty, so the fake refuses the stat
        // outright, as OpenSSH does.
        statDeniedPaths += "/restrita/segredo.txt"
        val files = opened()
        try {
            val entry = files.list("/").associateBy { it.name }.getValue("chain")

            // The target exists; it cannot be read. Permission denied is not a missing target.
            assertEquals(LinkTargetState.INACCESSIBLE, entry.targetState)
            assertEquals(false, entry.targetBroken)
            assertEquals("restrita/segredo.txt", entry.targetPath)
        } finally {
            files.close()
        }
    }

    @Test
    fun aRowAndItsTapReadTheFinalTargetTheSameWayWhenOnlyFollowingItIsRefused() = runBlocking {
        File(root, "alvo.txt").writeText("hello")
        Files.createSymbolicLink(root.toPath().resolve("chain-b"), Path.of("alvo.txt"))
        Files.createSymbolicLink(root.toPath().resolve("chain-a"), Path.of("chain-b"))
        // The Machine names the target (LSTAT answers) but refuses to follow to it (STAT is
        // denied): what the tap does is what the row shows.
        followingStatDeniedPaths += "/alvo.txt"
        val files = opened()
        try {
            val entries = files.list("/").associateBy { it.name }

            for (name in listOf("chain-a", "chain-b")) {
                val row = entries.getValue(name)
                assertEquals("$name row", LinkTargetState.INACCESSIBLE, row.targetState)
                assertEquals("$name row", null, row.targetKind)
                assertFalse("$name row", row.targetBroken)
                assertEquals(
                    "$name tap",
                    RemoteFilesError.PermissionDenied,
                    (runCatching { files.resolveListedPath("/$name") }.exceptionOrNull() as? RemoteFilesException)?.error,
                )
            }
            assertEquals("chain-b", entries.getValue("chain-a").targetPath)
        } finally {
            files.close()
        }
    }

    @Test
    fun aChainedLinkRowDescribesExactlyWhatItsTapOpens() = runBlocking {
        File(root, "docs").mkdir()
        File(root, "docs/alvo.pdf").writeBytes(ByteArray(1234))
        Files.createSymbolicLink(root.toPath().resolve("chain-b"), Path.of("docs/alvo.pdf"))
        Files.createSymbolicLink(root.toPath().resolve("chain-a"), Path.of("chain-b"))
        Files.createSymbolicLink(root.toPath().resolve("pasta"), Path.of("docs"))
        val files = opened()
        try {
            val entries = files.list("/").associateBy { it.name }

            for (name in listOf("chain-a", "chain-b", "pasta")) {
                val row = entries.getValue(name)
                val tapped = files.resolveListedPath("/$name")
                assertEquals("$name row", LinkTargetState.RESOLVED, row.targetState)
                assertEquals("$name path", tapped.path, row.resolvedTargetPath)
                assertEquals("$name kind", tapped.kind, row.targetKind)
                assertEquals("$name size", tapped.size, row.size)
                assertEquals("$name permissions", tapped.permissions, row.permissions)
            }
        } finally {
            files.close()
        }
    }

    @Test
    fun aLinkWrittenWithATrailingSlashMustLeadToAFolder() = runBlocking {
        File(root, "file.txt").writeText("hello")
        File(root, "docs").mkdir()
        Files.createSymbolicLink(root.toPath().resolve("slash-file"), Path.of("file.txt"))
        Files.createSymbolicLink(root.toPath().resolve("slash-folder"), Path.of("docs"))
        // The JDK drops a trailing slash from a link target on both ends, so the fake server
        // cannot store or read one; a real Machine's READLINK answers the bytes as written.
        val written = mapOf("/slash-file" to "file.txt/", "/slash-folder" to "docs/")
        val files = opened { sftp ->
            object : SftpClient by sftp {
                override suspend fun readlink(path: String): SftpResult<String> =
                    written[path]?.let { SftpResult.Success(it) } ?: sftp.readlink(path)
            }
        }
        try {
            val entries = files.list("/").associateBy { it.name }

            // `file.txt/` names a folder that is not there: the link is broken, as the kernel's
            // ENOTDIR says, and keeps its target exactly as written.
            val toFile = entries.getValue("slash-file")
            assertEquals("file.txt/", toFile.targetPath)
            assertEquals(LinkTargetState.MISSING, toFile.targetState)
            assertTrue(toFile.targetBroken)
            assertEquals(null, toFile.targetKind)
            assertEquals(
                RemoteFilesError.NotFound,
                (runCatching { files.resolveListedPath("/slash-file") }.exceptionOrNull() as? RemoteFilesException)?.error,
            )

            val toFolder = entries.getValue("slash-folder")
            assertEquals("docs/", toFolder.targetPath)
            assertEquals(LinkTargetState.RESOLVED, toFolder.targetState)
            assertEquals(FileKind.FOLDER, toFolder.targetKind)
            assertEquals("/docs", files.resolveListedPath("/slash-folder").path)
        } finally {
            files.close()
        }
    }

    @Test
    fun aNameAfterAFileInALinkTargetBreaksTheLink() = runBlocking {
        File(root, "file.txt").writeText("hello")
        Files.createSymbolicLink(root.toPath().resolve("through-file"), Path.of("file.txt/../file.txt"))
        val files = opened()
        try {
            val entry = files.list("/").associateBy { it.name }.getValue("through-file")

            // `..` after a file is ENOTDIR on the Machine, not a way back to the folder.
            assertEquals("file.txt/../file.txt", entry.targetPath)
            assertEquals(LinkTargetState.MISSING, entry.targetState)
        } finally {
            files.close()
        }
    }

    @Test
    fun aTransportFailureThrownWhileReadingALinkIsADisconnect() = runBlocking {
        File(root, "alvo.txt").writeText("hello")
        Files.createSymbolicLink(root.toPath().resolve("link"), Path.of("alvo.txt"))
        val files = opened { sftp ->
            object : SftpClient by sftp {
                override suspend fun readlink(path: String): SftpResult<String> =
                    throw TransportException("Transport lost while sending a readlink")
            }
        }
        try {
            val listing = runCatching { files.list("/") }.exceptionOrNull()
            assertTrue("Expected Disconnected, got $listing", (listing as? RemoteFilesException)?.error is RemoteFilesError.Disconnected)

            val tap = runCatching { files.resolveListedPath("/link") }.exceptionOrNull()
            assertTrue("Expected Disconnected, got $tap", (tap as? RemoteFilesException)?.error is RemoteFilesError.Disconnected)
        } finally {
            files.close()
        }
    }

    @Test
    fun aTransportFailureAfterAChangedHostKeyWhileReadingALinkIsTheMismatch() = runBlocking {
        File(root, "alvo.txt").writeText("hello")
        Files.createSymbolicLink(root.toPath().resolve("link"), Path.of("alvo.txt"))
        val files = opened { sftp ->
            object : SftpClient by sftp {
                override suspend fun readlink(path: String): SftpResult<String> {
                    server.changeHostKey(FakeTailscaleSshServer.generateHostKey())
                    server.rekey()
                    server.awaitSftpSessionClosed()
                    throw TransportException("Transport lost while sending a readlink")
                }
            }
        }
        try {
            val failure = runCatching { files.list("/") }.exceptionOrNull()
            val error = (failure as? RemoteFilesException)?.error

            assertTrue("Expected HostKeyMismatch, got $failure", error is RemoteFilesError.HostKeyMismatch)
            assertEquals(server.hostKeyFingerprint, (error as RemoteFilesError.HostKeyMismatch).presented.fingerprint)
        } finally {
            files.close()
        }
    }

    @Test
    fun eachLinkIsReadOncePerRowItsChainCrosses() = runBlocking {
        File(root, "alvo.txt").writeText("hello")
        Files.createSymbolicLink(root.toPath().resolve("chain-b"), Path.of("alvo.txt"))
        Files.createSymbolicLink(root.toPath().resolve("chain-a"), Path.of("chain-b"))
        val reads = java.util.concurrent.CopyOnWriteArrayList<String>()
        val files = opened { sftp ->
            object : SftpClient by sftp {
                override suspend fun readlink(path: String): SftpResult<String> {
                    reads += path
                    return sftp.readlink(path)
                }
            }
        }
        try {
            files.list("/")

            // chain-a's row reads chain-a and chain-b; chain-b's row reads chain-b.
            assertEquals(listOf("/chain-a", "/chain-b", "/chain-b"), reads.sorted())
        } finally {
            files.close()
        }
    }

    @Test
    fun aRowAndItsTapReadTheLinkItselfTheSameWayWhenOnlyNamingItIsRefused() = runBlocking {
        File(root, "alvo.txt").writeText("hello")
        Files.createSymbolicLink(root.toPath().resolve("link"), Path.of("alvo.txt"))
        // LSTAT on the link itself is refused; READLINK and the target's STAT still answer.
        linkStatDeniedPaths += "/link"
        val files = opened()
        try {
            val row = files.list("/").associateBy { it.name }.getValue("link")
            val tap = runCatching { files.resolveListedPath("/link") }.exceptionOrNull()

            assertEquals(RemoteFilesError.PermissionDenied, (tap as? RemoteFilesException)?.error)
            assertEquals(LinkTargetState.INACCESSIBLE, row.targetState)
            assertEquals(null, row.targetKind)
            assertFalse(row.targetBroken)
            // The target as written is still read for the second line.
            assertEquals("alvo.txt", row.targetPath)
        } finally {
            files.close()
        }
    }

    /** Remote files that record every READLINK path they send. */
    private suspend fun countingReadlinks(
        reads: MutableList<String>,
        answer: suspend (SftpClient, String) -> SftpResult<String> = { sftp, path -> sftp.readlink(path) },
    ): RemoteFiles = opened { sftp ->
        object : SftpClient by sftp {
            override suspend fun readlink(path: String): SftpResult<String> {
                reads += path
                return answer(sftp, path)
            }
        }
    }

    @Test
    fun aLinkListedThroughAnAliasedFolderIsReadOnce() = runBlocking {
        File(root, "real").mkdir()
        File(root, "real/alvo.txt").writeText("hello")
        Files.createSymbolicLink(root.toPath().resolve("real/link"), Path.of("alvo.txt"))
        Files.createSymbolicLink(root.toPath().resolve("alias"), Path.of("real"))
        val reads = java.util.concurrent.CopyOnWriteArrayList<String>()
        val files = countingReadlinks(reads)
        try {
            val row = files.list("/alias").associateBy { it.name }.getValue("link")

            assertEquals("alvo.txt", row.targetPath)
            assertEquals(LinkTargetState.RESOLVED, row.targetState)
            assertEquals("/real/alvo.txt", row.resolvedTargetPath)
            // The folder alias once, the listed link once.
            assertEquals(listOf("/alias", "/real/link"), reads.toList())
        } finally {
            files.close()
        }
    }

    @Test
    fun aRefusedReadlinkIsNotAskedAgainAndInventsNoTarget() = runBlocking {
        File(root, "alvo.txt").writeText("hello")
        Files.createSymbolicLink(root.toPath().resolve("link"), Path.of("alvo.txt"))
        val reads = java.util.concurrent.CopyOnWriteArrayList<String>()
        val files = countingReadlinks(reads) { sftp, path ->
            if (path == "/link") SftpResult.ServerError(SftpStatusCode.PERMISSION_DENIED, "denied") else sftp.readlink(path)
        }
        try {
            val row = files.list("/").associateBy { it.name }.getValue("link")

            assertEquals(null, row.targetPath)
            assertEquals(LinkTargetState.INACCESSIBLE, row.targetState)
            assertEquals(listOf("/link"), reads.toList())
        } finally {
            files.close()
        }
    }

    @Test
    fun aRowAndItsTapAgreeWhenOnlyTheFolderOwnStatIsRefused() = runBlocking {
        File(root, "d").mkdir()
        File(root, "d/alvo.txt").writeText("hello")
        Files.createSymbolicLink(root.toPath().resolve("d/link"), Path.of("alvo.txt"))
        // Opening /d/link never STATs /d itself: LSTAT, READLINK and the target's STAT answer.
        followingStatDeniedPaths += "/d"
        val files = opened()
        try {
            val row = files.list("/d").associateBy { it.name }.getValue("link")
            val tapped = files.resolveListedPath("/d/link")

            assertEquals(LinkTargetState.RESOLVED, row.targetState)
            assertEquals(tapped.path, row.resolvedTargetPath)
            assertEquals(tapped.kind, row.targetKind)
            assertEquals("alvo.txt", row.targetPath)
        } finally {
            files.close()
        }
    }

    @Test
    fun aRowAndItsTapAgreeWhenOnlyTheRootOwnStatIsRefused() = runBlocking {
        File(root, "alvo.txt").writeText("hello")
        Files.createSymbolicLink(root.toPath().resolve("link"), Path.of("alvo.txt"))
        followingStatDeniedPaths += "/"
        val files = opened()
        try {
            val row = files.list("/").associateBy { it.name }.getValue("link")
            val tapped = files.resolveListedPath("/link")

            assertEquals(LinkTargetState.RESOLVED, row.targetState)
            assertEquals(tapped.path, row.resolvedTargetPath)
            assertEquals("alvo.txt", row.targetPath)
        } finally {
            files.close()
        }
    }

    private suspend fun listedNames(vararg names: String): List<String> {
        for (name in names) File(root, name).writeText("x")
        val files = opened()
        try {
            return files.list("/", showHidden = true).map { it.name }
        } finally {
            files.close()
        }
    }

    @Test
    fun latinLettersBeyondLatinExtendedAWeighAsTheirBaseLetter() = runBlocking {
        // Ǎ (Latin Extended-B) and Ệ (Latin Extended Additional) read as a and e.
        assertEquals(
            listOf("abacate", "abacaxi", "\u01CDbaco", "exame", "\u1EC6xito", "fim"),
            listedNames("fim", "\u1EC6xito", "exame", "\u01CDbaco", "abacaxi", "abacate"),
        )
    }

    @Test
    fun greekNamesIgnoreCaseAndAccents() = runBlocking {
        assertEquals(
            listOf("\u03B1\u03BB\u03C6\u03B1", "\u0392\u03AE\u03C4\u03B1", "\u0393\u03AC\u03BC\u03BC\u03B1"),
            listedNames("\u0393\u03AC\u03BC\u03BC\u03B1", "\u0392\u03AE\u03C4\u03B1", "\u03B1\u03BB\u03C6\u03B1"),
        )
    }

    @Test
    fun digitsOfEveryScriptCountByValue() = runBlocking {
        // Arabic-Indic ٣ is 3 and Devanagari १० is 10; ٠٧ is 7 with a padding zero, so it ties
        // with 7 and exact text orders the two.
        assertEquals(
            listOf("arquivo2", "arquivo\u0663", "arquivo7", "arquivo\u0660\u0667", "arquivo\u0967\u0966", "arquivo11"),
            listedNames("arquivo11", "arquivo\u0967\u0966", "arquivo\u0660\u0667", "arquivo7", "arquivo\u0663", "arquivo2"),
        )
    }

    @Test
    fun punctuationFollowsTheRootCollationOrder() = runBlocking {
        // CLDR root: _ - , ; ! ? . ' ( @ * & # % + ~ $, all before digits and letters.
        assertEquals(
            listOf("_a", "-a", ",a", ";a", "!a", "?a", ".a", "'a", "(a", "@a", "*a", "&a", "#a", "%a", "+a", "~a", "\$a", "1a", "a"),
            listedNames("a", "1a", "\$a", "~a", "+a", "%a", "#a", "&a", "*a", "@a", "(a", "'a", ".a", "?a", "!a", ";a", ",a", "-a", "_a"),
        )
    }

    @Test
    fun digitRunsAsLongAsAFileNameStillCountByValue() = runBlocking {
        // 255 bytes is the longest name Linux (NAME_MAX), macOS and the fake server store. ICU's
        // numeric collation weighs at most 254 digits at a time; the 255-digit value still sorts
        // after every 254-digit one.
        val twoE253 = "2" + "0".repeat(253)
        val nines = "9".repeat(254)
        val tenE254 = "1" + "0".repeat(254)
        assertEquals(listOf(twoE253, nines, tenE254), listedNames(tenE254, nines, twoE253))
    }

    @Test
    fun supplementaryDigitsArrangeTheSameFromEveryPermutation() = runBlocking {
        // 𝟎 (U+1D7CE) is a decimal zero outside the BMP, so "1𝟎" is ten: after "9", before "1e"
        // would put "9" before ten. Every arrival order of the same names gives one arrangement.
        val zero = "\uD835\uDFCE"
        val one = "\uD835\uDFCF"
        val corpus = listOf(
            "1$zero", "1e", "9", "1", "1${zero}a", "${one}1", "10", "1${zero}${zero}", "1e1", "9e",
            "${one}${zero}x", "1x", "2", "1${zero}.txt", "a", "1" + "0".repeat(254), "2" + "0".repeat(253),
        )
        val rnd = java.util.Random(40)
        val permutations = listOf(corpus, corpus.reversed()) + (1..6).map { corpus.shuffled(rnd) }
        val files = opened()
        try {
            val listings = permutations.mapIndexed { index, names ->
                val folder = File(root, "perm$index")
                folder.mkdir()
                for (name in names) File(folder, name).writeText("x")
                files.list("/perm$index").map { it.name }
            }

            for ((index, listing) in listings.withIndex()) {
                assertEquals("permutation $index", listings.first(), listing)
            }
            val order = listings.first()
            // Ten in any script after nine; 1 then 1x, 1e1 after 1e; the 255-digit value last
            // among the numbers.
            assertTrue(order.indexOf("9") < order.indexOf("1$zero"))
            assertTrue(order.indexOf("9") < order.indexOf("10"))
            assertTrue(order.indexOf("1e") < order.indexOf("1e1"))
            assertTrue(order.indexOf("2" + "0".repeat(253)) < order.indexOf("1" + "0".repeat(254)))
            assertTrue(order.indexOf("1" + "0".repeat(254)) < order.indexOf("a"))
        } finally {
            files.close()
        }
    }
}
