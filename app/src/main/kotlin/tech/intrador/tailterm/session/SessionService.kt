package tech.intrador.tailterm.session

import android.app.Application
import android.app.ForegroundServiceStartNotAllowedException
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import tech.intrador.tailterm.Machine
import tech.intrador.tailterm.MainActivity
import tech.intrador.tailterm.R
import tech.intrador.tailterm.TailtermApplication

class SessionService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val sessions get() = (application as TailtermApplication).sessions
    private val notifications get() = getSystemService(NotificationManager::class.java)
    private var startId = 0
    private var observing = false
    private var stopping = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        notifications.createNotificationChannel(
            NotificationChannel(CHANNEL, getString(R.string.session_notification_channel), NotificationManager.IMPORTANCE_LOW),
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        this.startId = startId
        stopping = false
        // Promote even if the first Session already ended before the start was delivered.
        try {
            startForeground(NOTIFICATION_ID, notification(sessions.liveCount()), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } catch (_: ForegroundServiceStartNotAllowedException) {
            // Not started from the foreground; the app starts it again once it is back there.
            stopping = true
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent?.action == DISCONNECT_ALL) sessions.closeAll()
        if (!observing) {
            observing = true
            sessions.observeLiveCount(scope, ::updateNotification)
        }
        updateNotification(sessions.liveCount())
        return START_NOT_STICKY
    }

    private fun updateNotification(count: Int) {
        if (count > 0) {
            notifications.notify(NOTIFICATION_ID, notification(count))
        } else if (stopSelfResult(startId)) {
            stopping = true
            stopForeground(STOP_FOREGROUND_REMOVE)
        }
    }

    override fun onDestroy() {
        scope.cancel()
        if (!stopping) sessions.onServiceInterrupted()
        super.onDestroy()
    }

    private fun notification(count: Int): Notification {
        val openApp = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val disconnect = PendingIntent.getService(
            this, 0, Intent(this, SessionService::class.java).setAction(DISCONNECT_ALL),
            PendingIntent.FLAG_IMMUTABLE,
        )
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(getString(R.string.app_name))
            .setContentText(resources.getQuantityString(R.plurals.sessions_open_count, count, count))
            .setContentIntent(openApp)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            .addAction(Notification.Action.Builder(null, getString(R.string.session_disconnect_all), disconnect).build())
            .build()
    }

    companion object {
        private const val CHANNEL = "ssh_sessions"
        private const val NOTIFICATION_ID = 1
        private const val DISCONNECT_ALL = "tech.intrador.tailterm.DISCONNECT_ALL"

        // One registry for the service and its UI clients. The Application retains ended tabs
        // for terminal history when the service no longer has live Sessions to keep foreground.
        internal fun registry(
            context: Context,
            connector: SessionConnector,
            resolve: suspend (Machine) -> Machine,
            inForeground: () -> Boolean,
        ) = SessionRegistry(context.applicationContext as Application, connector, resolve) {
            start(context, inForeground())
        }

        /**
         * Starts the service that keeps live Sessions running in the background. Since Android 12
         * an app in the background may not start a foreground service
         * (https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start),
         * so nothing is started then; [SessionRegistry.onForeground] starts it once the app is
         * visible again.
         */
        private fun start(context: Context, inForeground: Boolean) {
            if (!inForeground) return
            try {
                context.startForegroundService(Intent(context, SessionService::class.java))
            } catch (_: ForegroundServiceStartNotAllowedException) {
                // The app left the foreground meanwhile; onForeground() tries again.
            }
        }
    }
}
