package tech.intrador.tailterm.session

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import tech.intrador.tailterm.R
import tech.intrador.tailterm.theme.spacing

/**
 * The wait for a Tailscale Approval: opens the link in the browser once, shows it, and lets the
 * owner open it again or cancel. The Session moves on by itself once the Approval is granted.
 */
@Composable
fun ApprovalPanel(phase: SessionPhase.AwaitingApproval, onOpened: () -> Unit, onCancel: () -> Unit) {
    ApprovalPanel(
        url = phase.url,
        browserOpened = phase.browserOpened,
        message = stringResource(R.string.approval_message),
        onOpened = onOpened,
        onCancel = onCancel,
    )
}

/**
 * The wait for the Tailscale Approval at [url], with [message] saying what continues once it is
 * granted. The link is opened in the browser once, unless [browserOpened]; [onOpened] records it.
 */
@Composable
fun ApprovalPanel(
    url: String,
    browserOpened: Boolean,
    message: String,
    onOpened: () -> Unit,
    onCancel: () -> Unit,
) {
    val context = LocalContext.current
    var noBrowser by remember(url) { mutableStateOf(false) }
    LaunchedEffect(url, browserOpened) {
        if (!browserOpened) {
            noBrowser = !openApprovalLink(context, url)
            onOpened()
        }
    }
    Surface(color = MaterialTheme.colorScheme.secondaryContainer, modifier = Modifier.fillMaxWidth()) {
        Column(
            modifier = Modifier.padding(horizontal = MaterialTheme.spacing.md, vertical = MaterialTheme.spacing.xs),
            verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.xs),
        ) {
            Text(stringResource(R.string.approval_title), style = MaterialTheme.typography.titleSmall)
            Text(message, style = MaterialTheme.typography.bodyMedium)
            SelectionContainer {
                Text(url, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.bodyMedium)
            }
            if (noBrowser) {
                Text(stringResource(R.string.approval_no_browser), color = MaterialTheme.colorScheme.error)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.sm)) {
                Button(onClick = { noBrowser = !openApprovalLink(context, url) }) {
                    Text(stringResource(R.string.approval_open))
                }
                TextButton(onClick = onCancel) { Text(stringResource(R.string.approval_cancel)) }
            }
        }
    }
}

/**
 * Opens [url] in the browser; false when no app could open it. The Session connector only ever
 * reports Approval URLs; this checks again, with the same rule, before handing one to another app.
 */
private fun openApprovalLink(context: Context, url: String): Boolean {
    if (!isApprovalUrl(url)) return false
    val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE)
    return try {
        context.startActivity(intent)
        true
    } catch (_: ActivityNotFoundException) {
        false
    }
}
