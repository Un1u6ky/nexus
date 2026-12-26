package nexus.android

import android.app.Application
import nexus.android.calls.SystemCallSource
import nexus.android.core.L
import nexus.android.notifications.NotificationRelay

/**
 * Owns the one AppModel for the whole process. The window, the background service, the boot receiver, and the
 * notification action all use it, so the core keeps running after the window closes.
 */
class NexusApplication : Application() {
    val model: AppModel by lazy { AppModel(this) }

    override fun onCreate() {
        super.onCreate()
        L.init(this)
        val shutdown = android.content.IntentFilter().apply { PhoneShutdown.actions.forEach(::addAction) }
        if (android.os.Build.VERSION.SDK_INT >= 33) {
            registerReceiver(ShutdownReceiver(), shutdown, RECEIVER_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(ShutdownReceiver(), shutdown)
        }
        // Android binds the notification listener on its own, even when no window is open. With background work
        // on, Nexus starts so the notifications reach the computers.
        NotificationRelay.onBind = {
            val on = getSharedPreferences("nexus", MODE_PRIVATE).getBoolean(BACKGROUND_KEY, false)
            if (on && BackgroundWork.permitted(this)) model.startInBackground()
        }
        // Android binds the in-call service when a call arrives. With background work on and Calls shared,
        // Nexus starts so the call state and controls reach computers even when it was not open.
        SystemCallSource.onServiceBound = {
            val prefs = getSharedPreferences("nexus", MODE_PRIVATE)
            val on = prefs.getBoolean(BACKGROUND_KEY, false) && prefs.getBoolean("shareCalls", false)
            if (on && BackgroundWork.permitted(this)) model.startInBackground()
        }
    }
}

val android.content.Context.nexus: AppModel
    get() = (applicationContext as NexusApplication).model
