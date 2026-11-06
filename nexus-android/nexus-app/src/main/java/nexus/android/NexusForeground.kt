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

class NexusForegroundService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // A null intent is Android bringing the service back after it stopped the process.
        val camera = intent?.getBooleanExtra(EXTRA_CAMERA, false) == true
        val nearby = intent == null || intent.getBooleanExtra(EXTRA_NEARBY, false)
        if (!camera && !nearby) {
            NexusForeground.failed()
            stopSelf()
            return START_NOT_STICKY
        }
        NexusForeground.camera = camera
        NexusForeground.nearby = nearby
        try {
            val notification = NexusForeground.notification(this, camera)
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(NOTIFICATION_ID, notification, NexusForeground.types(camera, nearby))
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            NexusForeground.entered()
        } catch (_: Exception) {
            NexusForeground.failed()
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent == null) nexus.startInBackground()
        return if (nexus.background) START_STICKY else START_NOT_STICKY
    }

    override fun onDestroy() {
        NexusForeground.running = false
        super.onDestroy()
    }

    companion object {
        const val EXTRA_CAMERA = "camera"
        const val EXTRA_NEARBY = "nearby"
        const val NOTIFICATION_ID = 7
    }
}

object NexusForeground {
    @Volatile var camera = false
    @Volatile var nearby = false
    @Volatile var running = false
    private val waiters = mutableListOf<(Boolean) -> Unit>()

    fun show(context: Context, camera: Boolean, nearby: Boolean, then: (Boolean) -> Unit) {
        if (!camera && !nearby) {
            hide(context)
            then(true)
            return
        }
        this.camera = camera
        this.nearby = nearby
        synchronized(waiters) { waiters.add(then) }
        val app = context.applicationContext
        val intent = Intent(app, NexusForegroundService::class.java)
            .putExtra(NexusForegroundService.EXTRA_CAMERA, camera)
            .putExtra(NexusForegroundService.EXTRA_NEARBY, nearby)
        try {
            if (running) app.startService(intent)
            else if (Build.VERSION.SDK_INT >= 26) app.startForegroundService(intent)
            else app.startService(intent)
        } catch (_: Exception) {
            this.camera = false
            this.nearby = false
            finish(false)
        }
    }

    fun hide(context: Context) {
        camera = false
        nearby = false
        running = false
        context.applicationContext.stopService(Intent(context, NexusForegroundService::class.java))
        finish(false)
    }

    fun entered() {
        running = true
        finish(true)
    }

    fun failed() {
        camera = false
        nearby = false
        running = false
        finish(false)
    }

    fun types(camera: Boolean, nearby: Boolean): Int {
        var type = 0
        if (nearby) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        if (camera && Build.VERSION.SDK_INT >= 30) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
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
        val text = if (camera) "Nexus is using the camera" else "Nexus is running in the background"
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
        return builder
            .setSmallIcon(android.R.drawable.ic_menu_upload)
            .setContentTitle("Nexus")
            .setContentText(text)
            .setContentIntent(open)
            .addAction(Notification.Action.Builder(null, "Send clipboard", send).build())
            .setOngoing(true)
            .build()
    }

    private fun finish(ok: Boolean) {
        val pending = synchronized(waiters) { waiters.toList().also { waiters.clear() } }
        pending.forEach { it(ok) }
    }

    private const val CHANNEL = "nexus-presence"
}
