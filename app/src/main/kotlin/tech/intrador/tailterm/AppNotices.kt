package tech.intrador.tailterm

import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier

/** The app's one snackbar state; provided around everything MainActivity draws. */
internal val LocalAppNotices = staticCompositionLocalOf<SnackbarHostState> {
    error("LocalAppNotices is provided by MainActivity")
}

/**
 * Shows the app's snackbar. MainActivity draws it over the screens; a surface with a window of its
 * own (a modal sheet, a full-screen dialog) covers that one, so it draws this in its own content.
 */
@Composable
internal fun AppNotices(modifier: Modifier = Modifier) = SnackbarHost(LocalAppNotices.current, modifier)
