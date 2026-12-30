package tech.intrador.tailterm.files

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeContentPadding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat
import me.saket.telephoto.zoomable.coil3.ZoomableAsyncImage
import tech.intrador.tailterm.AppNotices
import tech.intrador.tailterm.R
import tech.intrador.tailterm.theme.TailtermTheme
import tech.intrador.tailterm.theme.spacing

/**
 * The inline image viewer on black, edge to edge: the photo fills the screen behind the system
 * bars, and its back control sits at the top-left like the other screens. While the file
 * downloads, the same screen shows its progress and the download's one cancel; a failure offers
 * "Tentar de novo" for the same file. The content is always on black, so it uses the dark roles.
 */
@Composable
fun ImageViewer(
    state: FileDownload,
    onDismiss: () -> Unit,
    onRetry: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        // The viewer is black in light and dark mode alike: its own window keeps light system-bar
        // icons either way, so the clock and the indicators never vanish into the black.
        // DialogWindowProvider is implemented by the dialog's root layout: inside the content,
        // LocalView is the compose view that layout hosts, so the provider is its parent.
        (LocalView.current.parent as? DialogWindowProvider)?.window?.let { window ->
            SideEffect {
                WindowCompat.getInsetsController(window, window.decorView).apply {
                    isAppearanceLightStatusBars = false
                    isAppearanceLightNavigationBars = false
                }
            }
        }
        // Always the app's dark theme, since the content is always black. Plain text is white: the
        // scheme's own text colour is chosen for its grey background, not for black.
        TailtermTheme(dark = true) {
            CompositionLocalProvider(LocalContentColor provides Color.White) {
                Box(modifier = modifier.fillMaxSize().background(Color.Black)) {
                    when (state) {
                        is FileDownload.Running -> DownloadProgressContent(
                            name = state.entry.name,
                            progress = state.progress,
                            onCancel = onDismiss,
                            modifier = Modifier
                                .align(Alignment.Center)
                                .safeContentPadding(),
                        )

                        is FileDownload.Ready -> ZoomableAsyncImage(
                            model = state.cached,
                            contentDescription = state.entry.name,
                            modifier = Modifier.fillMaxSize(),
                        )

                        is FileDownload.Failed -> FailedDownload(
                            state,
                            onRetry,
                            modifier = Modifier
                                .align(Alignment.Center)
                                .safeContentPadding(),
                        )
                    }
                    // While it downloads, the progress's own Cancelar is the one way out.
                    if (state !is FileDownload.Running) {
                        // A translucent strip keeps the back control and the name legible over a
                        // light photo, as a photo viewer's chrome does, without hiding the image.
                        // Black at 60 % over a white photo composites to #666666, so the white
                        // back control and name keep 5.7:1 there, above WCAG's 4.5:1; at 40 %
                        // they had 2.85:1.
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .align(Alignment.TopStart)
                                .background(Color.Black.copy(alpha = 0.6f))
                                .safeContentPadding(),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            IconButton(
                                onClick = onDismiss,
                                colors = IconButtonDefaults.iconButtonColors(contentColor = Color.White),
                            ) {
                                Icon(
                                    painterResource(R.drawable.session_symbol_arrow_back),
                                    contentDescription = stringResource(R.string.files_nav_back),
                                )
                            }
                            Text(
                                state.entry.name,
                                style = MaterialTheme.typography.titleMedium,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.padding(start = MaterialTheme.spacing.xs),
                            )
                        }
                    }
                    // This window covers the snackbar the app draws, so it shows it itself.
                    AppNotices(
                        Modifier
                            .align(Alignment.BottomCenter)
                            .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom)),
                    )
                }
            }
        }
    }
}

@Composable
private fun FailedDownload(
    state: FileDownload.Failed,
    onRetry: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier.fillMaxWidth().padding(MaterialTheme.spacing.xl),
        verticalArrangement = Arrangement.spacedBy(MaterialTheme.spacing.md),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(remoteFilesErrorText(state.error, ErrorContext.IMAGE, state.entry.name))
        TextButton(onClick = onRetry) { Text(stringResource(R.string.files_retry)) }
    }
}
