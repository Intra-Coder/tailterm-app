package tech.intrador.tailterm.files

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import java.io.File
import tech.intrador.tailterm.AppNotices
import tech.intrador.tailterm.R

/** What happened when the downloaded file was handed to another app. */
sealed interface ExternalOpenOutcome {
    /** The chooser opened; the chosen app receives the read grant. */
    data object Opened : ExternalOpenOutcome

    /** No installed app opens this type, so no chooser was shown. */
    data object NoApp : ExternalOpenOutcome
}

/**
 * Hands [file] to an app that opens [mimeType], through a chooser, with a read-only grant for that
 * one URI. The file comes from the private download cache and is named [displayName] in the
 * receiving app. Nothing is written to shared storage.
 */
fun openDownloadedFile(
    context: Context,
    file: File,
    mimeType: String,
    displayName: String,
): ExternalOpenOutcome {
    val uri = FileProvider.getUriForFile(
        context,
        "${context.packageName}.downloads",
        file,
        displayName,
    )
    val view = Intent(Intent.ACTION_VIEW)
        .setDataAndType(uri, mimeType)
        // Read only, for this one file: the receiving app cannot write it or reach the cache.
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    // The chooser always resolves, even with no target, so ask the view intent itself. Android 11+
    // only reveals apps matched by the manifest's <queries>.
    if (view.resolveActivity(context.packageManager) == null) return ExternalOpenOutcome.NoApp
    val chooser = Intent.createChooser(view, context.getString(R.string.files_open_with))
        // createChooser copies the read grant; repeat it so the chooser itself can hand it on.
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    return try {
        context.startActivity(chooser)
        ExternalOpenOutcome.Opened
    } catch (e: ActivityNotFoundException) {
        // A race, or a chooser with no target after all: the message is still the reliable one.
        ExternalOpenOutcome.NoApp
    }
}

/**
 * The PDF download in progress, with the same progress and single cancel as the image viewer.
 * Cancelling and leaving are one: the dialog shows no "Fechar" of its own.
 */
@Composable
internal fun PdfDownloadDialog(
    state: FileDownload.Running,
    onCancel: () -> Unit,
) {
    Dialog(
        onDismissRequest = onCancel,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Surface(modifier = Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.surface) {
            Box(
                Modifier
                    .fillMaxSize()
                    .statusBarsPadding()
                    .navigationBarsPadding(),
                contentAlignment = Alignment.Center,
            ) {
                DownloadProgressContent(state.entry.name, state.progress, onCancel)
                // This window covers the snackbar the app draws, so it shows it itself.
                AppNotices(Modifier.align(Alignment.BottomCenter))
            }
        }
    }
}

/** The PDF download failed; the owner can try again for the same file or close it. */
@Composable
internal fun PdfFailedDialog(
    state: FileDownload.Failed,
    onRetry: () -> Unit,
    onDismiss: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        text = { Text(remoteFilesErrorText(state.error, ErrorContext.OPEN_EXTERNALLY, state.entry.name)) },
        confirmButton = {
            TextButton(onClick = onRetry) { Text(stringResource(R.string.files_retry)) }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.files_close)) }
        },
    )
}

/** No installed app opens PDFs, so there is nothing to choose. */
@Composable
internal fun PdfNoAppDialog(
    entry: FileEntry,
    onDismiss: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(entry.name) },
        text = { Text(stringResource(R.string.files_pdf_no_app)) },
        confirmButton = {
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.files_ok)) }
        },
    )
}

