package tech.intrador.tailterm.files

import java.io.File
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.attribute.FileTime
import java.nio.file.attribute.PosixFilePermission
import java.time.Instant
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.apache.sshd.server.session.ServerSession
import org.apache.sshd.sftp.server.AbstractSftpEventListenerAdapter
import org.apache.sshd.sftp.server.FileHandle
import org.apache.sshd.sftp.server.Handle
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.AuthAttempt
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.session.CloseReason
import tech.intrador.tailterm.session.FakeTailnet
import tech.intrador.tailterm.session.HostKey

/** Remote files through the only seam the UI uses, against the fake server's SFTP folder. */
class RemoteFilesTest {
    @get:Rule
    val temporary = TemporaryFolder()

    private lateinit var root: File
    private lateinit var server: FakeTailscaleSshServer
    private val hostKeys = InMemoryHostKeyStore()
    private var serverStopped = false

    @Before
    fun startServer() {
        root = temporary.newFolder("home")
        server = FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            acceptedUsers = setOf("alex", "macuser"),
        )
    }

    @After
    fun stopServer() {
        if (!serverStopped) server.close()
    }

    private fun connector(target: FakeTailscaleSshServer = server) = RemoteFilesConnector(
        port = target.port,
        resolver = FakeTailnet.default.resolver,
        dial = FakeTailnet.default.dial,
        hostKeys = hostKeys,
    )

    private fun machine(target: FakeTailscaleSshServer = server, loginUser: String = "alex") =
        Machine(target.host, loginUser = loginUser, name = "pine", hostKeys = listOf(target.hostKeyLine))

    private suspend fun opened(target: FakeTailscaleSshServer = server, loginUser: String = "alex"): RemoteFiles =
        when (val result = connector(target).open(machine(target, loginUser))) {
            is RemoteFilesOpenResult.Opened -> result.files
            else -> throw AssertionError("Expected the file browser to open, got $result")
        }

    @Test
    fun aCredentialFreeLoginReachesTheHomeFolderWithoutAnyOtherAuthMethod() = runBlocking {
        val files = opened()
        try {
            assertEquals("/", files.home())
            assertEquals(listOf(AuthAttempt("alex", "none")), server.authAttempts)
        } finally {
            files.close()
        }
    }

    @Test
    fun resolveFollowsAbsoluteHomeRelativeAndRelativePaths() = runBlocking {
        File(root, "home").mkdir()
        File(root, "home/docs").mkdir()
        File(root, "home/docs/nested").mkdir()
        File(root, "home/notes").mkdir()
        File(root, "docs").mkdir()
        FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            sftpHome = "/home",
            acceptedUsers = setOf("alex", "macuser"),
        ).use { homeServer ->
            val files = opened(homeServer)
            try {
                assertEquals("/home", files.home())

                val absolute = files.resolve("/home/docs", "/home/notes")
                assertEquals("/home/docs", absolute.path)
                assertEquals("docs", absolute.name)
                assertEquals(FileKind.FOLDER, absolute.kind)

                // The Login user's home is /home here, not the SFTP root.
                val fromHome = files.resolve("~/docs", "/home/notes")
                assertEquals("/home/docs", fromHome.path)
                assertEquals("/home", files.resolve("~", "/home/notes").path)
                assertEquals("/docs", files.resolve("/docs", "/home/notes").path)

                val relative = files.resolve("nested", "/home/docs")
                assertEquals("/home/docs/nested", relative.path)
                assertEquals("/home/docs", files.resolve("../docs", "/home/notes").path)
            } finally {
                files.close()
            }
        }
    }

    @Test
    fun resolveOfAMissingPathIsNotFound() = runBlocking {
        File(root, "docs").mkdir()
        val files = opened()
        try {
            assertEquals(RemoteFilesError.NotFound, failure { files.resolve("/missing", "/") })
            assertEquals(RemoteFilesError.NotFound, failure { files.resolve("missing", "/docs") })
            assertEquals(RemoteFilesError.NotFound, failure { files.resolve("~/missing", "/") })
        } finally {
            files.close()
        }
    }

    @Test
    fun theLoginUsesTheMachinesLoginUser() = runBlocking {
        val files = opened(loginUser = "macuser")
        files.close()

        assertEquals(listOf(AuthAttempt("macuser", "none")), server.authAttempts)
    }

    @Test
    fun listingPutsFoldersFirstThenSortsByNameAndReportsFields() = runBlocking {
        val folder = File(root, "notes").apply { mkdir() }
        val text = File(root, "A.md").apply { writeText("hello") }
        File(root, "b.txt").writeText("world!")
        File(root, ".env").writeText("SECRET=1")
        Files.setLastModifiedTime(text.toPath(), FileTime.from(Instant.ofEpochSecond(1_700_000_000)))
        Files.setPosixFilePermissions(
            text.toPath(),
            setOf(
                PosixFilePermission.OWNER_READ,
                PosixFilePermission.OWNER_WRITE,
                PosixFilePermission.OWNER_EXECUTE,
                PosixFilePermission.GROUP_READ,
                PosixFilePermission.GROUP_EXECUTE,
                PosixFilePermission.OTHERS_EXECUTE,
            ),
        )
        Files.setPosixFilePermissions(folder.toPath(), setOf(PosixFilePermission.OWNER_READ, PosixFilePermission.OWNER_WRITE, PosixFilePermission.OWNER_EXECUTE))

        val files = opened()
        try {
            val entries = files.list("/")

            assertEquals(listOf("notes", "A.md", "b.txt"), entries.map { it.name })
            val entry = entries.single { it.name == "A.md" }
            assertEquals("/A.md", entry.path)
            assertEquals(FileKind.FILE, entry.kind)
            assertEquals(null, entry.targetKind)
            assertEquals(5L, entry.size)
            assertEquals(Instant.ofEpochSecond(1_700_000_000), entry.modifiedAt)
            assertEquals(0b111101001, entry.permissions and 0b111111111)
            assertEquals(false, entry.hidden)

            val shown = files.list("/", showHidden = true)
            assertEquals(listOf("notes", ".env", "A.md", "b.txt"), shown.map { it.name })
            assertEquals(true, shown.single { it.name == ".env" }.hidden)
            assertEquals(FileKind.FOLDER, shown.single { it.name == "notes" }.kind)
        } finally {
            files.close()
        }
    }

    @Test
    fun linksAreListedWithTheirOwnKindAndTargetKindAndTargetDetails() = runBlocking {
        File(root, "docs").mkdir()
        val target = File(root, "a-long-target-name.txt").apply { writeText("hello") }
        Files.setLastModifiedTime(target.toPath(), FileTime.from(Instant.ofEpochSecond(1_700_000_000)))
        Files.createSymbolicLink(root.toPath().resolve("docs-link"), Path.of("docs"))
        Files.createSymbolicLink(root.toPath().resolve("file-link"), Path.of("a-long-target-name.txt"))
        Files.createSymbolicLink(root.toPath().resolve("broken"), Path.of("missing"))

        val files = opened()
        try {
            val entries = files.list("/").associateBy { it.name }

            val docsEntry = entries.getValue("docs")
            val docsLink = entries.getValue("docs-link")
            assertEquals(FileKind.LINK, docsLink.kind)
            assertEquals(FileKind.FOLDER, docsLink.targetKind)
            assertEquals(docsEntry.size, docsLink.size)
            assertEquals(docsEntry.modifiedAt, docsLink.modifiedAt)
            assertEquals(docsEntry.permissions, docsLink.permissions)

            val fileLink = entries.getValue("file-link")
            assertEquals(FileKind.LINK, fileLink.kind)
            assertEquals(FileKind.FILE, fileLink.targetKind)
            assertEquals(5L, fileLink.size)
            assertEquals(Instant.ofEpochSecond(1_700_000_000), fileLink.modifiedAt)

            val broken = entries.getValue("broken")
            assertEquals(FileKind.LINK, broken.kind)
            assertEquals(null, broken.targetKind)
        } finally {
            files.close()
        }
    }

    @Test
    fun aLinkToAFolderResolvesAndListsTheTargetFolder() = runBlocking {
        File(root, "docs").mkdir()
        File(root, "docs/a.txt").writeText("a")
        Files.createSymbolicLink(root.toPath().resolve("docs-link"), Path.of("docs"))
        val files = opened()
        try {
            val resolved = files.resolve("/docs-link", "/")
            assertEquals("/docs", resolved.path)
            assertEquals("docs", resolved.name)
            assertEquals(FileKind.FOLDER, resolved.kind)
            assertEquals(null, resolved.targetKind)

            val entries = files.list(resolved.path)
            assertEquals(listOf("a.txt"), entries.map { it.name })
            assertEquals("/docs/a.txt", entries.single().path)
            assertEquals(listOf("a.txt"), files.list("/docs-link").map { it.name })
        } finally {
            files.close()
        }
    }

    @Test
    fun aLinkToAFileResolvesToTheTargetFile() = runBlocking {
        File(root, "a-long-target-name.txt").writeText("hello")
        Files.createSymbolicLink(root.toPath().resolve("file-link"), Path.of("a-long-target-name.txt"))
        val files = opened()
        try {
            val resolved = files.resolve("/file-link", "/")
            assertEquals("/a-long-target-name.txt", resolved.path)
            assertEquals("a-long-target-name.txt", resolved.name)
            assertEquals(FileKind.FILE, resolved.kind)
            assertEquals(5L, resolved.size)
        } finally {
            files.close()
        }
    }

    @Test
    fun aBrokenLinkIsNotFound() = runBlocking {
        Files.createSymbolicLink(root.toPath().resolve("broken"), Path.of("missing"))
        val files = opened()
        try {
            assertEquals(RemoteFilesError.NotFound, failure { files.resolve("/broken", "/") })
            assertEquals(RemoteFilesError.NotFound, failure { files.list("/broken") })
        } finally {
            files.close()
        }
    }

    @Test
    fun aFolderThatCannotBeReadIsPermissionDenied() = runBlocking {
        Assume.assumeFalse(System.getProperty("user.name") == "root")
        val secret = File(root, "secret").apply { mkdir() }
        Files.setPosixFilePermissions(secret.toPath(), emptySet())
        val files = opened()
        try {
            val error = failure { files.list("/secret") }
            assertEquals(RemoteFilesError.PermissionDenied, error)
        } finally {
            files.close()
        }
    }

    @Test
    fun aPathThatCannotBeReadIsPermissionDenied() = runBlocking {
        Assume.assumeFalse(System.getProperty("user.name") == "root")
        val secret = File(root, "secret").apply { mkdir() }
        Files.setPosixFilePermissions(secret.toPath(), emptySet())
        val files = opened()
        try {
            val resolved = files.resolve("/secret", "/")
            assertEquals(FileKind.FOLDER, resolved.kind)
            assertEquals(RemoteFilesError.PermissionDenied, failure { files.list(resolved.path) })
        } finally {
            files.close()
        }
    }

    @Test
    fun aFolderThatNoLongerExistsIsNotFound() = runBlocking {
        val files = opened()
        try {
            assertEquals(RemoteFilesError.NotFound, failure { files.list("/missing") })
        } finally {
            files.close()
        }
    }

    @Test
    fun aDroppedConnectionIsDisconnected() = runBlocking {
        val files = opened()
        server.close()
        serverStopped = true

        val error = failure { files.list("/") }

        assertTrue("Expected Disconnected, got $error", error is RemoteFilesError.Disconnected)
        files.close()
    }

    @Test
    fun aDownloadedFileMatchesTheServerFileAndReportsProgressToItsFullSize() = runBlocking {
        val bytes = ByteArray(200_000) { ((it * 31 + 7) and 0xFF).toByte() }
        File(root, "photo.jpg").writeBytes(bytes)
        val cache = File(temporary.root, "cache/remote-files")
        val progress = mutableListOf<DownloadProgress>()
        val files = opened()
        try {
            val downloaded = files.download("/photo.jpg", cache) { progress += it }

            assertEquals(bytes.toList(), downloaded.readBytes().toList())
            assertEquals(bytes.size.toLong(), progress.last().downloadedBytes)
            assertEquals(bytes.size.toLong(), progress.last().totalBytes)
            assertEquals(0L, progress.first().downloadedBytes)
            assertEquals(setOf(bytes.size.toLong()), progress.map { it.totalBytes }.toSet())
            assertEquals(progress.map { it.downloadedBytes }.sorted(), progress.map { it.downloadedBytes })
            assertTrue("Expected several SFTP reads, got $progress", progress.size >= 3)
            assertEquals(listOf(downloaded), cache.listFiles()!!.toList())
        } finally {
            files.close()
        }
    }

    @Test
    fun cancellingADownloadStopsTheTransferAndLeavesNoFileInTheCache() = runBlocking {
        File(root, "big.bin").writeBytes(ByteArray(4 * 1024 * 1024) { (it and 0xFF).toByte() })
        val cache = File(temporary.root, "cache/remote-files")
        FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            sftpListener = SlowReads(delayMillis = 20),
        ).use { slow ->
            val files = opened(slow)
            try {
                val firstProgress = CountDownLatch(1)
                val job = launch(Dispatchers.IO) {
                    files.download("/big.bin", cache) { progress ->
                        if (progress.downloadedBytes > 0) firstProgress.countDown()
                    }
                }
                assertTrue("No download progress arrived", firstProgress.await(10, TimeUnit.SECONDS))

                job.cancelAndJoin()

                assertEquals(emptyList<File>(), cache.listFiles()?.toList().orEmpty())
            } finally {
                files.close()
            }
        }
    }

    @Test
    fun cancellingWhileTheLastHandleClosesLeavesNoCachedFile() = runBlocking {
        File(root, "photo.jpg").writeBytes(ByteArray(64 * 1024) { (it and 0xFF).toByte() })
        val cache = File(temporary.root, "cache/remote-files")
        val closing = CountDownLatch(1)
        val release = CountDownLatch(1)
        val held = FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            sftpListener = object : AbstractSftpEventListenerAdapter() {
                override fun closing(session: ServerSession, remoteHandle: String, localHandle: Handle) {
                    closing.countDown()
                    release.await(10, TimeUnit.SECONDS)
                }
            },
        )
        held.use { server ->
            val files = opened(server)
            try {
                val job = launch(Dispatchers.IO) { files.download("/photo.jpg", cache) }
                assertTrue("The download did not reach the handle close", closing.await(10, TimeUnit.SECONDS))

                job.cancel()
                release.countDown()
                withTimeout(10_000) { job.join() }

                assertEquals(emptyList<File>(), cache.listFiles()?.toList().orEmpty())
            } finally {
                release.countDown()
                files.close()
            }
        }
    }

    @Test
    fun aDownloadLargerThanItsLimitIsRefusedBeforeAnyFileIsCreated() = runBlocking {
        val size = 2L * 1024 * 1024
        File(root, "big.png").writeBytes(ByteArray(size.toInt()) { 7 })
        val cache = File(temporary.root, "cache/remote-files")
        val files = opened()
        try {
            val error = failure { files.download("/big.png", cache, maxBytes = 1024 * 1024) }

            assertEquals(RemoteFilesError.TooLarge(size), error)
            assertEquals(emptyList<File>(), cache.listFiles()?.toList().orEmpty())
        } finally {
            files.close()
        }
    }

    @Test
    fun aDownloadThatGrowsPastItsLimitIsStoppedAndLeavesNoCachedFile() = runBlocking {
        val file = File(root, "growing.png").apply { writeBytes(ByteArray(32 * 1024) { 1 }) }
        val cache = File(temporary.root, "cache/remote-files")
        val growing = FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            sftpListener = object : AbstractSftpEventListenerAdapter() {
                override fun reading(
                    session: ServerSession,
                    remoteHandle: String,
                    localHandle: FileHandle,
                    offset: Long,
                    data: ByteArray,
                    dataOffset: Int,
                    dataLen: Int,
                ) {
                    // The stat already happened, so the server now serves a file past the limit.
                    if (file.length() < 1024 * 1024) file.appendBytes(ByteArray(1024 * 1024) { 2 })
                }
            },
        )
        growing.use { server ->
            val files = opened(server)
            try {
                val error = failure { files.download("/growing.png", cache, maxBytes = 64 * 1024) }

                assertTrue("Expected TooLarge, got $error", error is RemoteFilesError.TooLarge)
                assertTrue(
                    "Expected more than the limit, got $error",
                    (error as RemoteFilesError.TooLarge).size > 64 * 1024,
                )
                assertEquals(emptyList<File>(), cache.listFiles()?.toList().orEmpty())
            } finally {
                files.close()
            }
        }
    }

    @Test
    fun aDownloadAtItsLimitSucceeds() = runBlocking {
        val bytes = ByteArray(64 * 1024) { (it and 0xFF).toByte() }
        File(root, "exact.png").writeBytes(bytes)
        val cache = File(temporary.root, "cache/remote-files")
        val files = opened()
        try {
            val downloaded = files.download("/exact.png", cache, maxBytes = bytes.size.toLong())

            assertEquals(bytes.toList(), downloaded.readBytes().toList())
        } finally {
            files.close()
        }
    }

    @Test
    fun aFileThatCannotBeReadIsPermissionDeniedAndLeavesNoCachedFile() = runBlocking {
        Assume.assumeFalse(System.getProperty("user.name") == "root")
        val secret = File(root, "secret.png").apply { writeBytes(byteArrayOf(1, 2, 3)) }
        Files.setPosixFilePermissions(secret.toPath(), emptySet())
        val cache = File(temporary.root, "cache/remote-files")
        val files = opened()
        try {
            val error = failure { files.download("/secret.png", cache) }

            assertEquals(RemoteFilesError.PermissionDenied, error)
            assertEquals(emptyList<File>(), cache.listFiles()?.toList().orEmpty())
        } finally {
            files.close()
        }
    }

    @Test
    fun aConnectionDroppedDuringTheDownloadIsDisconnectedAndLeavesNoCachedFile() = runBlocking {
        File(root, "photo.png").writeBytes(ByteArray(1024 * 1024) { (it and 0xFF).toByte() })
        val cache = File(temporary.root, "cache/remote-files")
        FakeTailscaleSshServer(sftpRoot = root.toPath(), sftpListener = DropOnRead).use { dropping ->
            val files = opened(dropping)
            try {
                val error = failure { files.download("/photo.png", cache) }

                assertTrue("Expected Disconnected, got $error", error is RemoteFilesError.Disconnected)
                assertEquals(emptyList<File>(), cache.listFiles()?.toList().orEmpty())
            } finally {
                files.close()
            }
        }
    }

    @Test
    fun relativeImageReferencesResolveAgainstTheMarkdownFilesFolder() = runBlocking {
        val files = opened()
        try {
            assertEquals("/docs/img.png", files.resolveImageReference("/docs/readme.md", "img.png"))
            assertEquals("/docs/img.png", files.resolveImageReference("/docs/readme.md", "./img.png"))
            assertEquals("/a/img.png", files.resolveImageReference("/docs/readme.md", "../a/img.png"))
            assertEquals(
                "/docs/my images/img.png",
                files.resolveImageReference("/docs/readme.md", "my images/img.png"),
            )
        } finally {
            files.close()
        }
    }

    @Test
    fun imageReferencesWithSpacesResolveInTheStandardAngleBracketAndPercentEncodedForms() = runBlocking {
        val files = opened()
        try {
            assertEquals(
                "/docs/my image.png",
                files.resolveImageReference("/docs/readme.md", "<my image.png>"),
            )
            assertEquals(
                "/docs/my image.png",
                files.resolveImageReference("/docs/readme.md", "my%20image.png"),
            )
            assertEquals(
                "/docs/my image.png",
                files.resolveImageReference("/docs/readme.md", "<my%20image.png>"),
            )
            assertEquals(
                "/a/my image.png",
                files.resolveImageReference("/docs/readme.md", "<../a/my image.png>"),
            )
            assertEquals(
                "/docs/café.png",
                files.resolveImageReference("/docs/readme.md", "caf%C3%A9.png"),
            )
        } finally {
            files.close()
        }
    }

    @Test
    fun encodedWebAddressesAndSchemesAreStillRefusedAfterDecoding() = runBlocking {
        val files = opened()
        try {
            assertEquals(null, files.resolveImageReference("/docs/readme.md", "%2F%2Fexample.com/img.png"))
            assertEquals(null, files.resolveImageReference("/docs/readme.md", "http%3A%2F%2Fexample.com/img.png"))
            assertEquals(null, files.resolveImageReference("/docs/readme.md", "https%3A%2F%2Fexample.com/img.png"))
            assertEquals(null, files.resolveImageReference("/docs/readme.md", "<https://example.com/img.png>"))
            assertEquals(
                null,
                files.resolveImageReference("/docs/readme.md", "%68%74%74%70%3A%2F%2Fexample.com/img.png"),
            )
            assertEquals(null, files.resolveImageReference("/docs/readme.md", "data%3Aimage/png;base64,AAAA"))
        } finally {
            files.close()
        }
    }

    @Test
    fun anImageReferenceHoldingANulCharacterIsRefused() = runBlocking {
        val files = opened()
        try {
            assertEquals(null, files.resolveImageReference("/docs/readme.md", "img%00.png"))
            assertEquals(null, files.resolveImageReference("/docs/readme.md", "<img%00.png>"))
            assertEquals(null, files.resolveImageReference("/docs/readme.md", "%00"))
            assertEquals(null, files.resolveImageReference("/docs/readme.md", "img\u0000.png"))
        } finally {
            files.close()
        }
    }

    @Test
    fun imageReferencesThatAreWebAddressesOrHaveAnotherSchemeAreRefused() = runBlocking {
        val files = opened()
        try {
            assertEquals(null, files.resolveImageReference("/docs/readme.md", "http://example.com/img.png"))
            assertEquals(null, files.resolveImageReference("/docs/readme.md", "https://example.com/img.png"))
            assertEquals(null, files.resolveImageReference("/docs/readme.md", "HTTPS://example.com/img.png"))
            assertEquals(null, files.resolveImageReference("/docs/readme.md", "data:image/png;base64,AAAA"))
            assertEquals(null, files.resolveImageReference("/docs/readme.md", "file:///etc/passwd"))
            assertEquals(null, files.resolveImageReference("/docs/readme.md", "//example.com/img.png"))
        } finally {
            files.close()
        }
    }

    @Test
    fun openActionFollowsTheExtensionInEitherCase() = runBlocking {
        val files = opened()
        try {
            val expected = mapOf(
                "notes.md" to OpenAction.EditText,
                "NOTES.MD" to OpenAction.EditText,
                "notes.txt" to OpenAction.EditText,
                "NOTES.TXT" to OpenAction.EditText,
                "photo.png" to OpenAction.ViewImage,
                "PHOTO.PNG" to OpenAction.ViewImage,
                "photo.jpg" to OpenAction.ViewImage,
                "PHOTO.JPG" to OpenAction.ViewImage,
                "photo.jpeg" to OpenAction.ViewImage,
                "PHOTO.JPEG" to OpenAction.ViewImage,
                "photo.gif" to OpenAction.ViewImage,
                "PHOTO.GIF" to OpenAction.ViewImage,
                "photo.webp" to OpenAction.ViewImage,
                "PHOTO.WEBP" to OpenAction.ViewImage,
                "document.pdf" to OpenAction.OpenExternally("application/pdf"),
                "DOCUMENT.PDF" to OpenAction.OpenExternally("application/pdf"),
                "archive.zip" to OpenAction.Unsupported,
                "README" to OpenAction.Unsupported,
            )
            for ((name, action) in expected) {
                assertEquals(name, action, files.openAction(entryNamed(name)))
            }
        } finally {
            files.close()
        }
    }

    @Test
    fun aHostKeyMatchingNoPinIsRefusedBeforeAnyLoginAttempt() = runBlocking {
        val published = FakeTailscaleSshServer.hostKeyLine(FakeTailscaleSshServer.generateHostKey())
        val reported = mutableListOf<HostKey>()

        val result = connector().open(
            Machine(server.host, name = "pine", hostKeys = listOf(published)),
            onHostKeyMismatch = { reported += it },
        )

        assertEquals(listOf(server.hostKeyFingerprint), reported.map { it.fingerprint })
        assertEquals(RemoteFilesOpenResult.Failed(CloseReason.HostKeyMismatch(reported.single())), result)
        assertEquals(emptyList<AuthAttempt>(), server.authAttempts)
    }

    @Test
    fun aMachineWithNoPinnedKeyIsNotLoggedInToBeforeTheOwnerConfirmsIt() = runBlocking {
        val attemptsWhenAsked = mutableListOf<List<AuthAttempt>>()

        val result = connector().open(
            Machine(server.host, name = "homelab", manual = true),
            HostKeyAccess.Confirm { attemptsWhenAsked += server.authAttempts; false },
        )
        val byDefault = connector().open(Machine(server.host, name = "homelab", manual = true))

        assertEquals(listOf(emptyList<AuthAttempt>()), attemptsWhenAsked)
        assertEquals(RemoteFilesOpenResult.Failed(CloseReason.HostKeyDeclined), result)
        assertEquals(RemoteFilesOpenResult.Failed(CloseReason.HostKeyDeclined), byDefault)
        assertEquals(emptyList<AuthAttempt>(), server.authAttempts)
        assertEquals(emptyList<String>(), hostKeys.remembered("homelab"))
    }

    @Test
    fun aConfirmedFirstUseKeyIsRememberedAndOpens() = runBlocking {
        val shown = mutableListOf<HostKey>()
        val manual = Machine(server.host, name = "homelab", manual = true)

        val result = connector().open(manual, HostKeyAccess.Confirm { key -> shown += key; true })

        (result as RemoteFilesOpenResult.Opened).files.close()
        assertEquals(listOf(server.hostKeyFingerprint), shown.map { it.fingerprint })
        assertEquals(listOf(server.hostKeyLine), hostKeys.remembered("homelab"))
        assertEquals(listOf(AuthAttempt("alex", "none")), server.authAttempts)
    }

    @Test
    fun aDeclinedFirstUseKeyLeavesNothingRememberedAndNoLogin() = runBlocking {
        val manual = Machine(server.host, name = "homelab", manual = true)

        val result = connector().open(manual, HostKeyAccess.Confirm { false })

        assertEquals(RemoteFilesOpenResult.Failed(CloseReason.HostKeyDeclined), result)
        assertEquals(emptyList<String>(), hostKeys.remembered("homelab"))
        assertEquals(emptyList<AuthAttempt>(), server.authAttempts)
    }

    @Test
    fun anApprovalIsReportedAndLeavingTheWaitEndsTheHeldLogin() = runBlocking {
        val url = "https://login.tailscale.com/a/abcdef1234567890"
        FakeTailscaleSshServer(
            sftpRoot = root.toPath(),
            checkModeBanners = mapOf("alex" to "# To authenticate, visit: $url\n"),
        ).use { checking ->
            val reported = CompletableDeferred<String>()
            val opening = async(Dispatchers.IO) {
                connector(checking).open(machine(checking), approvalAccess = ApprovalAccess.Wait { reported.complete(it) })
            }

            assertEquals(url, withTimeout(5_000) { reported.await() })
            val held = checking.awaitHeldLogin()
            opening.cancel()

            held.awaitClientGone()
            assertTrue(opening.isCancelled)
        }
    }

    @Test
    fun aMachineThatDoesNotServeSftpIsReported() = runBlocking {
        FakeTailscaleSshServer(sftpRoot = root.toPath(), sftpDisabled = true).use { disabled ->
            val result = connector(disabled).open(machine(disabled))

            assertEquals(RemoteFilesOpenResult.SftpUnavailable, result)
        }
    }

    @Test
    fun closingTheFilesReleasesTheConnection() = runBlocking {
        val files = opened()
        files.close()
        files.close()

        assertTrue(failure { files.list("/") } is RemoteFilesError.Disconnected)
        assertEquals(listOf(AuthAttempt("alex", "none")), server.authAttempts)
    }

    @Test
    fun aConnectionCompletedAsTheCallerIsCancelledIsClosed() = runBlocking {
        val sftpOpened = CountDownLatch(1)
        val release = CountDownLatch(1)
        val connector = RemoteFilesConnector(
            port = server.port,
            resolver = FakeTailnet.default.resolver,
            dial = FakeTailnet.default.dial,
            hostKeys = hostKeys,
            onOpened = {
                sftpOpened.countDown()
                release.await()
            },
        )
        val opening = async(Dispatchers.IO) { connector.open(machine()) }
        try {
            assertTrue("SFTP was not opened", sftpOpened.await(5, TimeUnit.SECONDS))
            opening.cancel()
            release.countDown()
            try {
                opening.await()
                throw AssertionError("Expected the opening to be cancelled")
            } catch (expected: CancellationException) {
                // The caller was cancelled as the connection completed; it must not survive.
            }
            server.awaitSftpSessionClosed()
        } finally {
            release.countDown()
            opening.cancel()
        }
    }

    private fun entryNamed(name: String) =
        FileEntry("/$name", name, FileKind.FILE, size = 0, modifiedAt = null, permissions = 0, hidden = false)

    private suspend fun failure(block: suspend () -> Unit): RemoteFilesError {
        try {
            block()
        } catch (e: RemoteFilesException) {
            return e.error
        }
        throw AssertionError("Expected a RemoteFilesException")
    }
}

/** Adds time to every SFTP read so a download is still in flight when a test cancels it. */
private class SlowReads(private val delayMillis: Long) : AbstractSftpEventListenerAdapter() {
    override fun reading(
        session: ServerSession,
        remoteHandle: String,
        localHandle: FileHandle,
        offset: Long,
        data: ByteArray,
        dataOffset: Int,
        dataLen: Int,
    ) {
        Thread.sleep(delayMillis)
    }
}

/** Cuts the SSH transport on the first SFTP read, as a dropped connection does. */
private object DropOnRead : AbstractSftpEventListenerAdapter() {
    override fun reading(
        session: ServerSession,
        remoteHandle: String,
        localHandle: FileHandle,
        offset: Long,
        data: ByteArray,
        dataOffset: Int,
        dataLen: Int,
    ) {
        session.ioSession.close(true)
        throw java.io.IOException("connection dropped")
    }
}