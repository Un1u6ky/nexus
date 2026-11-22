package nexus.android

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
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
        val microphone = intent?.getBooleanExtra(EXTRA_MICROPHONE, false) == true
        if (!camera && !nearby && !projection && !playback && !microphone) {
            NexusForeground.failed()
            stopSelf()
            return START_NOT_STICKY
        }
        val standby = intent?.getBooleanExtra(EXTRA_STANDBY, false) == true
        NexusForeground.camera = camera
        NexusForeground.nearby = nearby
        NexusForeground.projection = projection
        NexusForeground.playback = playback
        NexusForeground.microphone = microphone
        try {
            val notification = NexusForeground.notification(this, camera)
            if (Build.VERSION.SDK_INT >= 29) {
                val asks = ForegroundPlan.asks(
                    camera = camera,
                    microphone = microphone,
                    sound = projection || playback,
                    standby = standby,
                    cameraAllowed = granted(Manifest.permission.CAMERA),
                    microphoneAllowed = granted(Manifest.permission.RECORD_AUDIO),
                    cameraHeld = NexusForeground.cameraHeld,
                    microphoneHeld = NexusForeground.microphoneHeld,
                )
                var taken: ForegroundAsk? = null
                var refusal: Exception? = null
                for (ask in asks) {
                    val type = NexusForeground.types(ask.camera, true, projection && ask.sound, playback && ask.sound, ask.microphone)
                    try {
                        startForeground(NOTIFICATION_ID, notification, type)
                        NexusForeground.heldTypes = type
                        taken = ask
                        break
                    } catch (error: Exception) {
                        // Android refuses the camera, the microphone, and the sound types from the background.
                        // Keep the rest running instead of stopping it all.
                        refusal = error
                    }
                }
                val ask = taken ?: throw (refusal ?: IllegalStateException())
                // Before Android 11 the camera and the microphone work off screen in any foreground service.
                val limited = Build.VERSION.SDK_INT >= 30
                NexusForeground.cameraHeld = ask.camera || !limited
                NexusForeground.microphoneHeld = ask.microphone || !limited
                if (!ask.sound) {
                    NexusForeground.projection = false
                    NexusForeground.playback = false
                }
            } else {
                startForeground(NOTIFICATION_ID, notification)
                NexusForeground.cameraHeld = true
                NexusForeground.microphoneHeld = true
            }
            NexusForeground.entered()
            if (!NexusForeground.wanted) {
                // Hidden again before Android got here. The service is in the foreground now, so it may stop.
                NexusForeground.running = false
                NexusForeground.forgetTypes()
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

    private fun granted(name: String) = checkSelfPermission(name) == PackageManager.PERMISSION_GRANTED

    override fun onDestroy() {
        NexusForeground.running = false
        NexusForeground.forgetTypes()
        super.onDestroy()
    }

    companion object {
        const val EXTRA_CAMERA = "camera"
        const val EXTRA_NEARBY = "nearby"
        const val EXTRA_PROJECTION = "projection"
        const val EXTRA_PLAYBACK = "playback"
        const val EXTRA_MICROPHONE = "microphone"
        const val EXTRA_STANDBY = "standby"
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
    /**
     * The microphone goes to a computer. Since Android 11 a service without the microphone type hears only
     * silence once Nexus leaves the screen, so the computer lost the phone's sound there.
     */
    @Volatile var microphone = false
    /** The media session while a computer's sound plays, for the lock screen buttons. */
    @Volatile var mediaToken: android.media.session.MediaSession.Token? = null
    @Volatile var running = false
    /**
     * The running service has the camera or the microphone type, taken while Nexus was on screen. Android lets
     * a service have them off screen only then, and checks again each time the service is started, so a
     * service that has them is not started again for what it already has.
     */
    @Volatile var cameraHeld = false
    @Volatile var microphoneHeld = false
    /** The types the running service entered the foreground with. */
    @Volatile var heldTypes = 0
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
        microphone: Boolean = this.microphone,
        standby: Boolean = false,
        then: (Boolean) -> Unit,
    ) {
        if (!camera && !nearby && !projection && !playback && !microphone) {
            hide(context)
            then(true)
            return
        }
        this.camera = camera
        this.nearby = nearby
        this.projection = projection
        this.playback = playback
        this.microphone = microphone
        wanted = true
        val app = context.applicationContext
        if (running && !starting && covered(app, camera, projection, playback, microphone, standby)) {
            // Starting the service again from the background takes the camera and the microphone away from it.
            // It already has every type asked for: only the notification changes.
            runCatching { app.getSystemService(NotificationManager::class.java)?.notify(NexusForegroundService.NOTIFICATION_ID, notification(app, camera)) }
            then(true)
            return
        }
        synchronized(waiters) { waiters.add(then) }
        val intent = Intent(app, NexusForegroundService::class.java)
            .putExtra(NexusForegroundService.EXTRA_CAMERA, camera)
            .putExtra(NexusForegroundService.EXTRA_NEARBY, nearby)
            .putExtra(NexusForegroundService.EXTRA_PROJECTION, projection)
            .putExtra(NexusForegroundService.EXTRA_PLAYBACK, playback)
            .putExtra(NexusForegroundService.EXTRA_MICROPHONE, microphone)
            .putExtra(NexusForegroundService.EXTRA_STANDBY, standby)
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
        microphone = false
        wanted = false
        forgetTypes()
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
        microphone = false
        starting = false
        wanted = false
        running = false
        forgetTypes()
        finish(false)
    }

    fun forgetTypes() {
        cameraHeld = false
        microphoneHeld = false
        heldTypes = 0
    }

    private fun covered(context: Context, camera: Boolean, projection: Boolean, playback: Boolean, microphone: Boolean, standby: Boolean): Boolean {
        if (Build.VERSION.SDK_INT < 29) return true
        val ask = ForegroundPlan.asks(
            camera = camera,
            microphone = microphone,
            sound = projection || playback,
            standby = standby,
            cameraAllowed = context.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED,
            microphoneAllowed = context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED,
            cameraHeld = cameraHeld,
            microphoneHeld = microphoneHeld,
        ).first()
        return ForegroundPlan.covered(types(ask.camera, true, projection, playback, ask.microphone), heldTypes)
    }

    fun types(camera: Boolean, nearby: Boolean, projection: Boolean = false, playback: Boolean = false, microphone: Boolean = false): Int {
        var type = 0
        if (nearby) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        if (camera && Build.VERSION.SDK_INT >= 30) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
        if (projection) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
        if (playback) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
        if (microphone && Build.VERSION.SDK_INT >= 30) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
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
            microphone -> L.t("Nexus is using the microphone")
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
