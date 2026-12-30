package tech.intrador.tailterm

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import androidx.annotation.DrawableRes
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.Button
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.withStarted
import androidx.compose.ui.res.stringResource

private const val TAILSCALE_PACKAGE = "com.tailscale.ipn"

@Composable
internal fun VpnOffNotice(
    machines: List<Machine>,
    onRetry: () -> Unit,
    modifier: Modifier = Modifier,
    /** Drawn over the message where the notice is all the screen shows; it follows the system's mode. */
    @DrawableRes illustration: Int? = null,
) {
    val context = LocalContext.current
    val routes = remember(context) { (context.applicationContext as TailtermApplication).routes }
    val retry by rememberUpdatedState(onRetry)
    var request by rememberSaveable { mutableIntStateOf(0) }
    var errorMessage by rememberSaveable { mutableIntStateOf(0) }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(machines, request) {
        if (request > 0) {
            routes.awaitRoute(machines)
            // A reconnect starts the foreground service, which Android refuses to an app in the
            // background; a route that comes up meanwhile waits for the owner to come back.
            lifecycle.withStarted { retry() }
        }
    }
    Column(modifier, horizontalAlignment = if (illustration != null) Alignment.CenterHorizontally else Alignment.Start) {
        val message = stringResource(when {
            errorMessage != 0 -> errorMessage
            request > 0 -> R.string.vpn_waiting
            else -> R.string.vpn_off
        })
        if (illustration != null) EmptyState(illustration, message, Modifier.weight(1f)) else Text(message)
        Button(onClick = {
            try {
                @Suppress("DEPRECATION") // The typed flags overload requires API 33.
                context.packageManager.getPackageInfo(TAILSCALE_PACKAGE, 0)
            } catch (_: PackageManager.NameNotFoundException) {
                errorMessage = R.string.vpn_app_missing
                request = 0
                return@Button
            }
            try {
                context.startActivity(Intent("com.tailscale.ipn.CONNECT_VPN").setClassName(
                    TAILSCALE_PACKAGE, "$TAILSCALE_PACKAGE.AutomationActivity",
                ))
                errorMessage = 0
                request++
            } catch (_: ActivityNotFoundException) {
                errorMessage = R.string.vpn_app_open_failed
                request = 0
            } catch (_: SecurityException) {
                errorMessage = R.string.vpn_app_open_failed
                request = 0
            }
        }) { Text(stringResource(R.string.vpn_connect)) }
    }
}
