package tech.intrador.tailterm.files

import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.intrador.tailterm.InMemoryHostKeyStore
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.fakessh.FakeTailscaleSshServer
import tech.intrador.tailterm.session.FakeTailnet

/**
 * The breadcrumb the File browser keeps in state: one segment per folder from the root to the
 * current one, where only the last segment — the folder on screen — is current, so the others
 * are the taps that climb back up.
 */
class FileBrowserBreadcrumbTest {
    @get:Rule
    val temporary = TemporaryFolder()

    @Test
    fun aNestedFoldersSegmentsRunFromTheRootWithOnlyTheLastCurrent() = runBlocking {
        val docs = temporary.newFolder("home", "docs")
        docs.resolve("inner").mkdir()
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            browser.awaitState { !it.loading && it.path == "/home/docs" }
            browser.dispatch(FileBrowserEvent.Open(browser.state.value.entries.single { it.name == "inner" }))
            assertEquals("/home/docs/inner", browser.awaitState { !it.loading }.path)

            assertEquals(
                listOf(
                    BreadcrumbSegment(label = "/", path = "/", current = false),
                    BreadcrumbSegment(label = "home", path = "/home", current = false),
                    BreadcrumbSegment(label = "docs", path = "/home/docs", current = false),
                    BreadcrumbSegment(label = "inner", path = "/home/docs/inner", current = true),
                ),
                browser.state.value.breadcrumbs,
            )
        }
    }

    @Test
    fun theHomeFoldersOnlySegmentIsCurrent() = runBlocking {
        withBrowser { browser, _ ->
            val home = browser.openHome()

            assertEquals(
                listOf(
                    BreadcrumbSegment(label = "/", path = "/", current = false),
                    BreadcrumbSegment(label = "home", path = "/home", current = true),
                ),
                home.breadcrumbs,
            )
        }
    }

    @Test
    fun navigatingToARootFolderMarksItAloneAsCurrent() = runBlocking {
        val top = temporary.newFolder("top")
        withBrowser { browser, _ ->
            browser.openHome()

            browser.dispatch(FileBrowserEvent.GoTo("/top"))
            assertEquals("/top", browser.awaitState { !it.loading }.path)

            assertEquals(
                listOf(
                    BreadcrumbSegment(label = "/", path = "/", current = false),
                    BreadcrumbSegment(label = "top", path = "/top", current = true),
                ),
                browser.state.value.breadcrumbs,
            )
        }
    }

    @Test
    fun theRootItselfIsASingleCurrentSegment() = runBlocking {
        withBrowser { browser, _ ->
            browser.openHome()

            browser.dispatch(FileBrowserEvent.GoTo("/"))
            assertEquals("/", browser.awaitState { !it.loading }.path)

            assertEquals(
                listOf(BreadcrumbSegment(label = "/", path = "/", current = true)),
                browser.state.value.breadcrumbs,
            )
        }
    }

    @Test
    fun theSegmentsFollowNavigationBackUp() = runBlocking {
        val docs = temporary.newFolder("home", "docs")
        docs.resolve("inner").mkdir()
        withBrowser { browser, _ ->
            val home = browser.openHome()
            browser.dispatch(FileBrowserEvent.Open(home.entries.single { it.name == "docs" }))
            browser.awaitState { !it.loading && it.path == "/home/docs" }
            browser.dispatch(FileBrowserEvent.Open(browser.state.value.entries.single { it.name == "inner" }))
            browser.awaitState { !it.loading && it.path == "/home/docs/inner" }

            browser.dispatch(FileBrowserEvent.GoTo("/home/docs"))
            browser.awaitState { !it.loading && it.path == "/home/docs" }

            assertEquals(
                listOf(
                    BreadcrumbSegment(label = "/", path = "/", current = false),
                    BreadcrumbSegment(label = "home", path = "/home", current = false),
                    BreadcrumbSegment(label = "docs", path = "/home/docs", current = true),
                ),
                browser.state.value.breadcrumbs,
            )
        }
    }

    private suspend fun FileBrowser.openHome(): FileBrowserState {
        dispatch(FileBrowserEvent.Start)
        return awaitState { !it.loading }.also { assertEquals("/home", it.path) }
    }

    private suspend fun FileBrowser.awaitState(predicate: (FileBrowserState) -> Boolean): FileBrowserState =
        withTimeout(15_000) { state.first(predicate) }

    private suspend fun CoroutineScope.withBrowser(
        test: suspend (FileBrowser, FakeTailscaleSshServer) -> Unit,
    ) {
        File(temporary.root, "home").mkdirs()
        FakeTailscaleSshServer(
            sftpRoot = temporary.root.toPath(),
            sftpHome = "/home",
        ).use { server ->
            val browser = FileBrowser(
                connector = RemoteFilesConnector(
                    port = server.port,
                    resolver = FakeTailnet.default.resolver,
                    dial = FakeTailnet.default.dial,
                    hostKeys = InMemoryHostKeyStore(),
                ),
                machine = Machine(server.host, loginUser = "alex", name = "lab", hostKeys = listOf(server.hostKeyLine)),
                scope = this,
            )
            try {
                test(browser, server)
            } finally {
                browser.dispatch(FileBrowserEvent.Close)
            }
        }
    }
}
