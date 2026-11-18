package nexus.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import nexus.android.core.L

class NexusForegroundService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Coming back while the phone turns off makes the power-off wait on the radios and end in a reboot.
        if (PhoneShutdown.leaving(this, intent?.action)) {
            NexusForeground.failed()
            // Started in the foreground, Android waits for a notification and ends the app without one. Show it and leave at once.
            runCatching {
                val notification = NexusForeground.notification(this, false)
                if (Build.VERSION.SDK_INT >= 29) startForeground(NOTIFICATION_ID, notification, NexusForeground.types(false, true))
                else startForeground(NOTIFICATION_ID, notification)
            }
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        // A null intent is Android bringing the service back after it stopped the process.
        val camera = intent?.getBooleanExtra(EXTRA_CAMERA, false) == true
        val nearby = intent == null || intent.getBooleanExtra(EXTRA_NEARBY, false)
        val projection = intent?.getBooleanExtra(EXTRA_PROJECTION, false) == true
        val playback = intent?.getBooleanExtra(EXTRA_PLAYBACK, false) == true
        if (!camera && !nearby && !projection && !playback) {
            NexusForeground.failed()
            stopSelf()
            return START_NOT_STICKY
        }
        NexusForeground.camera = camera
        NexusForeground.nearby = nearby
        NexusForeground.projection = projection
        NexusForeground.playback = playback
        try {
            val notification = NexusForeground.notification(this, camera)
            if (Build.VERSION.SDK_INT >= 29) {
                try {
                    startForeground(NOTIFICATION_ID, notification, NexusForeground.types(camera, nearby, projection, playback))
                } catch (error: Exception) {
                    // Android can refuse the sound types from the background. Keep the rest running instead of stopping it all.
                    if ((!projection && !playback) || (!camera && !nearby)) throw error
                    NexusForeground.projection = false
                    NexusForeground.playback = false
                    startForeground(NOTIFICATION_ID, notification, NexusForeground.types(camera, nearby))
                }
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            NexusForeground.entered()
            if (!NexusForeground.wanted) {
                // Hidden again before Android got here. The service is in the foreground now, so it may stop.
                NexusForeground.running = false
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
        } catch (_: Exception) {
            NexusForeground.failed()
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent == null) nexus.startInBackground()
        val sticky = PhoneShutdown.sticky(nexus.background, PhoneShutdown.leaving(this, null))
        return if (sticky) START_STICKY else START_NOT_STICKY
    }

    override fun onDestroy() {
        NexusForeground.running = false
        super.onDestroy()
    }

    companion object {
        const val EXTRA_CAMERA = "camera"
        const val EXTRA_NEARBY = "nearby"
        const val EXTRA_PROJECTION = "projection"
        const val EXTRA_PLAYBACK = "playback"
        const val NOTIFICATION_ID = 7
    }
}

object NexusForeground {
    @Volatile var camera = false
    @Volatile var nearby = false
    /** This phone's sound goes to a computer (a media projection). */
    @Volatile var projection = false
    /** A computer's sound plays on this phone. */
    @Volatile var playback = false
    /** The media session while a computer's sound plays, for the lock screen buttons. */
    @Volatile var mediaToken: android.media.session.MediaSession.Token? = null
    @Volatile var running = false
    /** Whether the service should be up. It goes false when Nexus hides it. */
    @Volatile var wanted = false
    /**
     * Asked to start in the foreground and not there yet. Android ends the whole app when such a service is
     * stopped before it shows its notification: turning the phone asked and hid it within a moment.
     */
    @Volatile private var starting = false
    private val waiters = mutableListOf<(Boolean) -> Unit>()

    fun show(
        context: Context,
        camera: Boolean,
        nearby: Boolean,
        projection: Boolean = this.projection,
        playback: Boolean = this.playback,
        then: (Boolean) -> Unit,
    ) {
        if (!camera && !nearby && !projection && !playback) {
            hide(context)
            then(true)
            return
        }
        this.camera = camera
        this.nearby = nearby
        this.projection = projection
        this.playback = playback
        wanted = true
        synchronized(waiters) { waiters.add(then) }
        val app = context.applicationContext
        val intent = Intent(app, NexusForegroundService::class.java)
            .putExtra(NexusForegroundService.EXTRA_CAMERA, camera)
            .putExtra(NexusForegroundService.EXTRA_NEARBY, nearby)
            .putExtra(NexusForegroundService.EXTRA_PROJECTION, projection)
            .putExtra(NexusForegroundService.EXTRA_PLAYBACK, playback)
        try {
            if (running) app.startService(intent)
            else if (Build.VERSION.SDK_INT >= 26) {
                starting = true
                app.startForegroundService(intent)
            } else app.startService(intent)
        } catch (_: Exception) {
            this.camera = false
            this.nearby = false
            starting = false
            wanted = false
            finish(false)
        }
    }

    fun hide(context: Context) {
        camera = false
        nearby = false
        projection = false
        playback = false
        wanted = false
        // A service still on its way to the foreground stops itself once it is there.
        if (!starting) {
            running = false
            context.applicationContext.stopService(Intent(context, NexusForegroundService::class.java))
        }
        finish(false)
    }

    fun entered() {
        starting = false
        running = true
        finish(wanted)
    }

    fun failed() {
        camera = false
        nearby = false
        projection = false
        playback = false
        starting = false
        wanted = false
        running = false
        finish(false)
    }

    fun types(camera: Boolean, nearby: Boolean, projection: Boolean = false, playback: Boolean = false): Int {
        var type = 0
        if (nearby) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        if (camera && Build.VERSION.SDK_INT >= 30) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
        if (projection) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
        if (playback) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
        if (type == 0) type = ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        return type
    }

    fun notification(context: Context, camera: Boolean): Notification {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) {
            manager?.createNotificationChannel(
                NotificationChannel(CHANNEL, "Nexus", NotificationManager.IMPORTANCE_LOW),
            )
        }
        val text = when {
            camera -> L.t("Nexus is using the camera")
            projection -> L.t("Nexus is sending this phone's sound")
            playback -> L.t("Nexus is playing a computer's sound")
            else -> L.t("Nexus is running in the background")
        }
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            Notification.Builder(context, CHANNEL)
        } else {
            Notification.Builder(context)
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val open = PendingIntent.getActivity(context, 0, Intent(context, MainActivity::class.java), flags)
        val send = PendingIntent.getActivity(
            context,
            1,
            Intent(context, ClipboardSendActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            flags,
        )
        builder
            .setSmallIcon(R.drawable.ic_stat_nexus)
            .setContentTitle("Nexus")
            .setContentText(text)
            .setContentIntent(open)
            .addAction(Notification.Action.Builder(null, L.t("Send clipboard"), send).build())
            .setOngoing(true)
        // While a computer's sound plays, the shade and the lock screen show its media buttons.
        val token = mediaToken
        if (playback && token != null) builder.setStyle(Notification.MediaStyle().setMediaSession(token))
        return builder.build()
    }

    private fun finish(ok: Boolean) {
        val pending = synchronized(waiters) { waiters.toList().also { waiters.clear() } }
        pending.forEach { it(ok) }
    }

    private const val CHANNEL = "nexus-presence"
}
