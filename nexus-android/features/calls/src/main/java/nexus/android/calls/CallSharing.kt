package nexus.android.calls

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.net.Uri
import android.os.Handler

/** Phone-side switches for calls and call history, with their Android runtime permissions. */
object CallSharing {
    const val HISTORY = "call-history"

    val callsPermissions = arrayOf(Manifest.permission.READ_PHONE_STATE, Manifest.permission.ANSWER_PHONE_CALLS)
    val historyPermissions = arrayOf(Manifest.permission.READ_CALL_LOG)

    fun permissions(feature: String): Array<String> =
        if (feature == HISTORY) historyPermissions.copyOf() else callsPermissions.copyOf()

    fun callsAllowed(context: Context): Boolean =
        callsPermissions.all { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    fun historyAllowed(context: Context): Boolean =
        historyPermissions.all { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    fun allowed(context: Context, feature: String): Boolean =
        if (feature == HISTORY) historyAllowed(context) else callsAllowed(context)
}

/** Tells the phone that the system call log changed, coalescing the bursts one call causes. */
class CallLogWatcher(context: Context, private val main: Handler, private val onChanged: () -> Unit) {
    private val app = context.applicationContext
    private var observer: ContentObserver? = null
    private var scheduled = false
    private val fire = Runnable {
        scheduled = false
        onChanged()
    }

    fun start() {
        if (observer != null) return
        val watch = object : ContentObserver(main) {
            override fun onChange(selfChange: Boolean) = schedule()
            override fun onChange(selfChange: Boolean, uri: Uri?) = schedule()
            private fun schedule() {
                if (scheduled) return
                scheduled = true
                main.postDelayed(fire, 250)
            }
        }
        runCatching {
            app.contentResolver.registerContentObserver(CallHistory.uri, true, watch)
            observer = watch
        }
    }

    fun stop() {
        observer?.let { runCatching { app.contentResolver.unregisterContentObserver(it) } }
        observer = null
        main.removeCallbacks(fire)
        scheduled = false
    }
}
