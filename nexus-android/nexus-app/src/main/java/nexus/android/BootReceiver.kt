package nexus.android

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Starts Nexus in the background after a reboot or an update, when background work is on. */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED && intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        PhoneShutdown.clear(context)
        val on = context.getSharedPreferences("nexus", Context.MODE_PRIVATE).getBoolean(BACKGROUND_KEY, false)
        if (!on || !BackgroundWork.permitted(context)) return
        context.nexus.startInBackground()
    }
}
