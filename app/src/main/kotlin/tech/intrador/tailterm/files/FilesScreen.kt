package tech.intrador.tailterm.files

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import java.time.ZoneId
import tech.intrador.tailterm.EmptyState
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.R
import tech.intrador.tailterm.VpnOffNotice
import tech.intrador.tailterm.session.ApprovalPanel
import tech.intrador.tailterm.session.CloseReason
import tech.intrador.tailterm.session.HostKeyDialog
import tech.intrador.tailterm.session.HostKeyMismatchDialog
import tech.intrador.tailterm.session.closeReasonText
import tech.intrador.tailterm.ScreenBackHandler
import tech.intrador.tailterm.theme.spacing

/**
 * The "Arquivos" browser for one Machine: home folder first, folders before files, hidden
 * entries behind the top bar's eye, pull to refresh, and breadcrumbs to climb. Back, by the
 * system or the top bar's arrow, retraces the folders the owner visited and leaves once back
 * where the visit started; the top bar's close control leaves in one tap from anywhere. It
 * holds one connection of its own and closes it when [onLeave] is called. System Back that ends
 * the visit is left to the caller, which must then end it as [onLeave] does, by clearing
 * [FilesVisit.viewModelStore].
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FilesScreen(
    visit: FilesVisit,
    services: FileBrowserServices,
    onLeave: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val factory = remember(visit) {
        viewModelFactory {
            initializer {
                FilesViewModel(services, visit.machine)
            }
        }
    }
    val viewModel = remember(visit) {
        ViewModelProvider(visit.viewModelStore, factory).get("files", FilesViewModel::class.java)
    }
    val state = viewModel.browsing.collectAsState().value
    val machine = state.machine
    val accessProblem = state.accessProblem
    val mismatch = (accessProblem as? FilesAccessProblem.Login)?.reason as? CloseReason.HostKeyMismatch
    val approval = state.approval
    val fileState = viewModel.fileState
    LaunchedEffect(viewModel) { viewModel.start() }

    fun leave() {
        viewModel.close()
        // This visit's store is never the Activity's; clearing it cannot disturb other screens.
        visit.viewModelStore.clear()
        onLeave()
    }

    // The browser's live state decides, not the one this composition shows, which can be older.
    fun back() {
        if (!viewModel.goBack()) leave()
    }

    state.editor?.let { editor ->
        val field = remember(editor.textRevision) { TextFieldState(editor.text) }
        LaunchedEffect(field) {
            snapshotFlow { field.text.toString() }.collect { viewModel.syncEditorText(editor.textRevision, it) }
        }
        fun sendEditorEvent(event: EditorEvent): Boolean {
            // The input buffer may be one snapshot ahead when the owner taps Save or Close.
            viewModel.syncEditorText(editor.textRevision, field.text.toString())
            return viewModel.editorEvent(event)
        }
        // The editor covers the listing and handles back itself, asking before unsaved changes
        // go. A reconnect started from it shows its Approval inside it and its key dialogs over it.
        TextEditor(editor, field, approval, viewModel, { sendEditorEvent(it) }, modifier)
        state.hostKeyToConfirm?.let { hostKey ->
            HostKeyDialog(
                machine = machine,
                hostKey = hostKey,
                onAccept = viewModel::acceptHostKey,
                onDecline = viewModel::declineHostKey,
            )
        }
        val editorMismatch = editor.hostKeyMismatch
        if (editorMismatch != null && !editor.hostKeyMismatchSeen) {
            HostKeyMismatchDialog(
                machine = machine,
                presented = editorMismatch.presented,
                // Unsaved edits are not dropped silently: the editor asks first, as on leaving it.
                onClose = { if (sendEditorEvent(EditorEvent.AcknowledgeMismatch)) leave() },
                closeLabel = stringResource(R.string.files_close),
                target = fileBrowserTargetText(FileBrowserTarget(editor.entry.path, FileBrowserTargetKind.FILE)),
            )
        }
        return
    }

    // Back that stays in the visit is the browser's; Back that ends it is the caller's, which
    // previews the screen behind during a predictive back gesture. The commit still asks the
    // browser (commitFallback): its live state may have a step this composition has not shown.
    ScreenBackHandler(enabled = !state.backLeavesVisit, commitFallback = true) { back() }

    if (mismatch != null) {
        HostKeyMismatchDialog(
            machine = machine,
            presented = mismatch.presented,
            onClose = ::leave,
            closeLabel = stringResource(R.string.files_close),
            target = state.accessTarget?.let { fileBrowserTargetText(it) },
        )
    }

    state.hostKeyToConfirm?.let { hostKey ->
        HostKeyDialog(
            machine = machine,
            hostKey = hostKey,
            onAccept = viewModel::acceptHostKey,
            onDecline = viewModel::declineHostKey,
        )
    }

    Scaffold(
        modifier = modifier,
        topBar = {
            FilesTopBar(
                machine = machine,
                state = state,
                onBack = ::back,
                onClose = ::leave,
                onToggleHidden = viewModel::toggleHidden,
            )
        },
    ) { contentPadding ->
        Column(
            Modifier
                .fillMaxSize()
                .padding(contentPadding),
        ) {
            Surface(color = MaterialTheme.colorScheme.surfaceContainerLow, modifier = Modifier.fillMaxWidth()) {
                PathBar(state, viewModel)
            }
            HorizontalDivider()
            Box(Modifier.weight(1f).fillMaxWidth()) {
                when {
                    accessProblem != null -> AccessProblem(
                        machine = machine,
                        problem = accessProblem,
                        target = state.accessTarget,
                        onLeave = ::leave,
                        onReconnect = viewModel::reconnect,
                    )

                    approval != null -> Column(Modifier.fillMaxSize()) {
                        ConnectingNotice(
                            machine,
                            Modifier.padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm),
                        )
                        // Cancelling ends the waiting login and returns to where the browser was opened.
                        // While a download's retry waits here, Cancelar cancels that download, as
                        // Back does, and the visit stays in its folder.
                        ApprovalPanel(
                            url = approval.url,
                            browserOpened = approval.browserOpened,
                            message = stringResource(R.string.files_approval_message),
                            onOpened = viewModel::approvalOpened,
                            onCancel = if (state.download != null) viewModel::dismissDownload else ::leave,
                        )
                    }

                    else -> BrowserContent(state, viewModel)
                }
            }
        }
    }

    state.editorOpenRefusal?.let { refusal ->
        AlertDialog(
            onDismissRequest = viewModel::dismissEditorOpenRefusal,
            title = { Text(refusal.entry.name) },
            text = { Text(remoteFilesErrorText(refusal.error, ErrorContext.EDITOR_READ)) },
            confirmButton = {
                TextButton(onClick = viewModel::dismissEditorOpenRefusal) { Text(stringResource(R.string.files_close)) }
            },
        )
    }

    fileState.selectedFile?.let { file ->
        AlertDialog(
            onDismissRequest = viewModel::dismissFile,
            title = { Text(stringResource(R.string.files_unsupported_title)) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.sm)) {
                    MiddleEllipsizedText(
                        file.name,
                        style = MaterialTheme.typography.titleSmall,
                    )
                    Text(stringResource(R.string.files_unsupported_size, sizeText(file.size)))
                    Text(stringResource(R.string.files_unsupported_types))
                }
            },
            confirmButton = {
                TextButton(onClick = viewModel::dismissFile) { Text(stringResource(R.string.files_ok)) }
            },
        )
    }

    // A retry reconnecting can wait on the owner's Approval or a first-use host key, or stop on
    // an access problem (the VPN off, with its Ligar, or a mismatch warning): all of them are
    // content or dialogs of this screen, underneath the download's own full-screen dialog. The
    // download stays pending underneath — never cancelled just to show them — instead of
    // covering them; Back, and the Cancelar of an Approval it waits on, still cancel it. When the
    // prompt resolves, the same download is back: its modal re-enters composition exactly once,
    // so the external-app hand-off cannot fire twice.
    val downloadCovered = approval != null || state.hostKeyToConfirm != null || accessProblem != null
    if (!downloadCovered) {
        state.download?.let { download ->
            when (val action = download.action) {
                OpenAction.ViewImage -> ImageViewer(
                    state = download,
                    onDismiss = viewModel::dismissDownload,
                    onRetry = viewModel::retryDownload,
                )

                is OpenAction.OpenExternally -> when (download) {
                    is FileDownload.Running ->
                        PdfDownloadDialog(download, onCancel = viewModel::dismissDownload)

                    is FileDownload.Ready -> {
                        val context = LocalContext.current
                        LaunchedEffect(download) {
                            // End the download first so a rotation cannot offer the same chooser twice.
                            viewModel.externalOpenStarted()
                            when (openDownloadedFile(context, download.cached, action.mimeType, download.entry.name)) {
                                ExternalOpenOutcome.Opened -> Unit
                                ExternalOpenOutcome.NoApp -> viewModel.externalNoApp(download.entry)
                            }
                        }
                    }

                    is FileDownload.Failed -> PdfFailedDialog(
                        state = download,
                        onRetry = viewModel::retryDownload,
                        onDismiss = viewModel::dismissDownload,
                    )
                }

                else -> Unit
            }
        }
    }

    fileState.noAppFor?.let { entry ->
        PdfNoAppDialog(entry, onDismiss = viewModel::dismissNoApp)
    }
}

@Composable
private fun AccessProblem(
    machine: Machine,
    problem: FilesAccessProblem,
    target: FileBrowserTarget?,
    onLeave: () -> Unit,
    onReconnect: () -> Unit,
) {
    Column(
        Modifier
            .fillMaxSize()
            .padding(MaterialTheme.spacing.xl),
        verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.lg, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        val reason = (problem as? FilesAccessProblem.Login)?.reason
        if (reason == CloseReason.VpnOff) {
            target?.let { Text(fileBrowserTargetText(it)) }
            // The same notice as a Session: Tailscale is asked to connect only on the owner's tap,
            // and the file browser reconnects once a tailnet route is up.
            VpnOffNotice(listOf(machine), onRetry = onReconnect)
        } else {
            val message = when (problem) {
                is FilesAccessProblem.Login ->
                    stringResource(R.string.files_access_failed, machine.name, closeReasonText(problem.reason))
                FilesAccessProblem.SftpUnavailable -> stringResource(R.string.files_access_sftp, machine.name)
            }
            Text(
                target?.let {
                    stringResource(R.string.files_error_with_target, fileBrowserTargetText(it), message)
                } ?: message,
                color = MaterialTheme.colorScheme.onSurface,
            )
            // A changed host key ends here, like a Session; a Machine without SFTP will not serve
            // files on a second try either.
            if (reason != null && reason !is CloseReason.HostKeyMismatch) {
                Button(onClick = onReconnect) { Text(stringResource(R.string.files_reconnect)) }
            }
        }
        Button(onClick = onLeave) { Text(stringResource(R.string.files_close)) }
    }
}

@Composable
@OptIn(ExperimentalMaterial3Api::class)
private fun BrowserContent(state: FileBrowserState, viewModel: FilesViewModel) {
    if (state.loading && state.path.isEmpty()) {
        Column(
            Modifier.fillMaxSize().padding(MaterialTheme.spacing.xl),
            verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.lg, Alignment.CenterVertically),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            CircularProgressIndicator()
            if (state.connecting) ConnectingNotice(state.machine)
        }
    } else {
        Column(Modifier.fillMaxSize()) {
            if (state.loading) LinearProgressIndicator(Modifier.fillMaxWidth())
            if (state.connecting) {
                ConnectingNotice(
                    state.machine,
                    Modifier.padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm),
                )
            }
            // A typed path's failure shows on the open path entry instead.
            state.listingFailure
                ?.takeUnless { it.target.kind == FileBrowserTargetKind.PATH && state.pathEntry != null }
                ?.let { ErrorNotice(it, viewModel::retryListing) }
            PullToRefreshBox(
                isRefreshing = state.refreshing,
                onRefresh = viewModel::refresh,
                modifier = Modifier.weight(1f).fillMaxWidth(),
            ) {
                key(state.path) { Listing(state, viewModel) }
            }
        }
    }
}

@Composable
private fun ConnectingNotice(machine: Machine, modifier: Modifier = Modifier) {
    Text(
        stringResource(R.string.files_connecting, machine.name),
        modifier = modifier.semantics { liveRegion = LiveRegionMode.Polite },
    )
}

@Composable
private fun Listing(state: FileBrowserState, viewModel: FilesViewModel) {
    val scroll = state.scrollPosition
    val listState = rememberLazyListState(scroll?.index ?: 0, scroll?.offset ?: 0)
    if (state.path.isNotEmpty()) {
        DisposableEffect(state.path, listState) {
            onDispose {
                viewModel.rememberScroll(
                    state.path,
                    FolderScrollPosition(listState.firstVisibleItemIndex, listState.firstVisibleItemScrollOffset),
                )
            }
        }
    }
    LazyColumn(
        Modifier.fillMaxSize(),
        state = listState,
        contentPadding = PaddingValues(bottom = MaterialTheme.spacing.xl),
    ) {
        if (state.entries.isEmpty() && state.path.isNotEmpty()) {
            item {
                EmptyState(
                    R.drawable.art_empty_folder,
                    title = stringResource(R.string.files_empty),
                    modifier = Modifier.fillParentMaxHeight(),
                    // Hidden files are left out of the listing without a word, so only a listing
                    // that shows them can say there is nothing here.
                    line = if (state.showHidden) stringResource(R.string.art_empty_folder_line) else null,
                )
            }
        }
        items(state.entries, key = { it.path }) { entry ->
            EntryRow(entry = entry, onClick = { viewModel.open(entry) }, enabled = !state.connecting)
        }
    }
}

/**
 * One entry of the listing: the kind icon a tap on it will act through, the name shortened in
 * the middle so its extension stays visible, and a second line that says where a link points
 * or what the file measures. Folders, and links to them, measure nothing.
 */
@Composable
private fun EntryRow(
    entry: FileEntry,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    ListItem(
        modifier = modifier.clickable(enabled = enabled, onClick = onClick),
        leadingContent = { EntryIcon(entry) },
        supportingContent = { EntrySecondLine(entry) },
    ) {
        MiddleEllipsizedText(entry.name)
    }
}

/** What the entry reads as: the one classification behind its icon, its tint and its spoken kind. */
private enum class EntryAppearance { Folder, Text, Image, Pdf, File, BrokenLink, PlainLink }

/**
 * How a tap on [entry] reads, before any other detail: a broken link first, then a folder or a
 * link's folder target, then the action the file's kind gets. A resolved link promises what its
 * final target does, not what its own name — or the first hop's — reads as, so the action comes
 * from the resolved target's name. A link whose chain does not resolve promises nothing.
 */
private fun appearanceOf(entry: FileEntry): EntryAppearance {
    if (entry.kind == FileKind.LINK && entry.targetBroken) return EntryAppearance.BrokenLink
    if (entry.kind == FileKind.LINK && entry.targetState != LinkTargetState.RESOLVED) return EntryAppearance.PlainLink
    if (entry.kind == FileKind.FOLDER || entry.targetKind == FileKind.FOLDER) return EntryAppearance.Folder
    val effectiveName = if (entry.kind == FileKind.LINK) {
        entry.resolvedTargetPath?.let { RemotePath.nameOf(it) }?.takeIf { it.isNotEmpty() && it != "/" } ?: entry.name
    } else {
        entry.name
    }
    return when (RemoteFiles.openActionForName(effectiveName)) {
        OpenAction.EditText -> EntryAppearance.Text
        OpenAction.ViewImage -> EntryAppearance.Image
        is OpenAction.OpenExternally -> EntryAppearance.Pdf
        OpenAction.Unsupported -> EntryAppearance.File
    }
}

@Composable
private fun EntryAppearance.drawable() = when (this) {
    EntryAppearance.Folder -> R.drawable.files_entry_folder
    EntryAppearance.Text -> R.drawable.files_entry_text
    EntryAppearance.Image -> R.drawable.files_entry_image
    EntryAppearance.Pdf -> R.drawable.files_entry_pdf
    EntryAppearance.File -> R.drawable.files_entry_file
    EntryAppearance.BrokenLink -> R.drawable.files_entry_broken_link
    EntryAppearance.PlainLink -> R.drawable.files_entry_link_badge
}

@Composable
private fun EntryAppearance.tint() = when (this) {
    EntryAppearance.Folder -> MaterialTheme.colorScheme.onPrimaryContainer
    EntryAppearance.BrokenLink -> MaterialTheme.colorScheme.error
    else -> MaterialTheme.colorScheme.onSurfaceVariant
}

/** The kind words for TalkBack: a link names what it points to, a broken one says so. */
@Composable
private fun EntryAppearance.kindText() = when (this) {
    EntryAppearance.Folder -> stringResource(R.string.files_kind_folder)
    EntryAppearance.Text -> stringResource(R.string.files_kind_text)
    EntryAppearance.Image -> stringResource(R.string.files_kind_image)
    EntryAppearance.Pdf -> stringResource(R.string.files_kind_pdf)
    EntryAppearance.File -> stringResource(R.string.files_kind_file)
    EntryAppearance.BrokenLink -> stringResource(R.string.files_entry_broken_link)
    EntryAppearance.PlainLink -> stringResource(R.string.files_kind_link)
}

/**
 * The icon for [entry]'s tap: what [FilesViewModel.open] does with it, never another promise. It
 * sits on a rounded tile, in the primary container for a folder and neutral for the rest.
 */
@Composable
private fun EntryIcon(entry: FileEntry) {
    val appearance = appearanceOf(entry)
    val badged = entry.kind == FileKind.LINK && appearance != EntryAppearance.BrokenLink &&
        appearance != EntryAppearance.PlainLink
    val tile = if (appearance == EntryAppearance.Folder) {
        MaterialTheme.colorScheme.primaryContainer
    } else {
        MaterialTheme.colorScheme.surfaceContainerHigh
    }
    Box(
        Modifier
            .size(40.dp)
            .background(tile, MaterialTheme.shapes.medium),
        contentAlignment = Alignment.Center,
    ) {
        Icon(
            painter = painterResource(appearance.drawable()),
            contentDescription = if (entry.kind == FileKind.LINK && badged) {
                stringResource(R.string.files_kind_link_to, appearance.kindText())
            } else {
                appearance.kindText()
            },
            tint = appearance.tint(),
            modifier = Modifier.size(24.dp),
        )
        if (badged) {
            Box(
                Modifier
                    .align(Alignment.BottomEnd)
                    .size(16.dp)
                    .background(MaterialTheme.colorScheme.surface, CircleShape),
            ) {
                Icon(
                    painter = painterResource(R.drawable.files_entry_link_badge),
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier
                        .align(Alignment.Center)
                        .size(12.dp),
                )
            }
        }
    }
}

/**
 * The second line: a link says where it points, a broken one that it leads nowhere; a file says
 * its size and time, and a folder only its time — a folder's inode size is not its contents.
 */
@Composable
private fun EntrySecondLine(entry: FileEntry) {
    val targetPath = entry.targetPath
    when {
        entry.kind == FileKind.LINK && entry.targetBroken ->
            MetadataText(stringResource(R.string.files_entry_broken_link))

        entry.kind == FileKind.LINK && targetPath != null ->
            MiddleEllipsizedText(
                stringResource(R.string.files_entry_link_target, targetPath),
                style = MaterialTheme.typography.bodySmall,
            )

        entry.kind == FileKind.LINK ->
            MetadataText(stringResource(R.string.files_kind_link))

        entry.kind == FileKind.FOLDER -> MetadataText(modifiedText(entry))

        else -> MetadataText(
            stringResource(R.string.files_entry_file_details, sizeText(entry.size), modifiedText(entry)),
        )
    }
}

/** Metadata stays on one small line, in the muted colour the list item gives its second line. */
@Composable
private fun MetadataText(text: String) {
    Text(text, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
}

@Composable
private fun ErrorNotice(failure: FileBrowserFailure, onRetry: () -> Unit) {
    Surface(
        color = MaterialTheme.colorScheme.errorContainer,
        shape = MaterialTheme.shapes.medium,
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm),
    ) {
        Column(Modifier.padding(horizontal = MaterialTheme.spacing.lg, vertical = MaterialTheme.spacing.sm)) {
            Text(
                listingFailureText(failure),
                color = MaterialTheme.colorScheme.onErrorContainer,
                modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
            )
            TextButton(onClick = onRetry) { Text(stringResource(R.string.files_retry)) }
        }
    }
}

@Composable
internal fun sizeText(size: Long): String = sizeText(readableSize(size))

/** [size] for a message that sets it against a limit it exceeds; see [readableSizeAboveLimit]. */
@Composable
internal fun sizeAboveLimitText(size: Long): String = sizeText(readableSizeAboveLimit(size))

@Composable
private fun sizeText(size: ReadableSize): String {
    val withUnit = when (size.unit) {
        SizeUnit.BYTES -> R.string.files_size_bytes
        SizeUnit.KIB -> R.string.files_size_kib
        SizeUnit.MIB -> R.string.files_size_mib
    }
    return stringResource(withUnit, size.number)
}

/** The zone is read whenever the row is drawn again, never kept from an earlier one. */
private fun modifiedText(entry: FileEntry): String =
    entry.modifiedAt?.let { modifiedAtText(it, ZoneId.systemDefault()) } ?: "—"
