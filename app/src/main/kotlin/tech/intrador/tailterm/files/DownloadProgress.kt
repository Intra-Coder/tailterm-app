package tech.intrador.tailterm.files

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import tech.intrador.tailterm.R
import tech.intrador.tailterm.theme.spacing

/**
 * The progress of one download and its single cancel, shared by the image viewer and the PDF
 * hand-off so both show the same progress and stop the same way. A short "Baixando…" heads it;
 * the file's own name sits under it. There is no "Fechar": closing and cancelling are one.
 */
@Composable
internal fun DownloadProgressContent(
    name: String,
    progress: DownloadProgress,
    onCancel: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier.fillMaxWidth().padding(MaterialTheme.spacing.xl),
        verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.md),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(stringResource(R.string.files_download_title), style = MaterialTheme.typography.titleMedium)
        Text(
            name,
            style = MaterialTheme.typography.bodyMedium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        val total = progress.totalBytes
        if (total > 0) {
            val fraction = (progress.downloadedBytes.toFloat() / total).coerceIn(0f, 1f)
            LinearProgressIndicator(
                progress = { fraction },
                modifier = Modifier.fillMaxWidth(),
            )
            Text(
                stringResource(
                    R.string.files_download_progress,
                    sizeText(progress.downloadedBytes),
                    sizeText(total),
                ),
            )
        } else {
            LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
            Text(sizeText(progress.downloadedBytes))
        }
        TextButton(onClick = onCancel) { Text(stringResource(R.string.files_download_cancel)) }
    }
}
