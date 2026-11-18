package nexus.android

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * The phone is turning off. While Nexus runs in the background it holds Bluetooth, a multicast lock,
 * and a foreground service that asks to be started again if it is killed. Leaving those up makes the
 * shutdown wait on the radios, and the restart turns the power-off into a reboot.
 */
object PhoneShutdown {
    const val PREF = "shutting-down-at"

    val actions = listOf(
        "android.intent.action.ACTION_SHUTDOWN",
        "android.intent.action.REBOOT",
        "android.intent.action.QUICKBOOT_POWEROFF",
        "com.htc.intent.action.QUICKBOOT_POWEROFF",
    )

    /** Set in this process as soon as a shutdown broadcast arrives. A new process does not see it. */
    @Volatile var inProcess = false

    fun isShutdown(action: String?): Boolean = action != null && action in actions

    /**
     * Drop the service instead of keeping it. [marked] is the flag saved for a process the system
     * starts again during the same shutdown. [systemRequested] is the property the phone sets before
     * it tells apps to stop.
     */
    fun leave(action: String?, marked: Boolean, systemRequested: Boolean): Boolean =
        inProcess || marked || systemRequested || isShutdown(action)

    /** Background work asks to come back after a kill. Not while the phone is turning off. */
    fun sticky(background: Boolean, leaving: Boolean): Boolean = background && !leaving

    /** A mark counts only if it was made after this boot. One left from the last power-off is stale. */
    fun markedThisBoot(markedAt: Long, bootedAt: Long): Boolean = markedAt > 0 && markedAt >= bootedAt

    fun mark(context: Context) {
        inProcess = true
        prefs(context).edit().putLong(PREF, System.currentTimeMillis()).commit()
    }

    fun stored(context: Context): Boolean =
        markedThisBoot(prefs(context).getLong(PREF, 0L), System.currentTimeMillis() - android.os.SystemClock.elapsedRealtime())

    fun leaving(context: Context, action: String?): Boolean = leave(action, stored(context), systemRequested())

    fun clear(context: Context) {
        inProcess = false
        val saved = prefs(context)
        if (saved.contains(PREF)) saved.edit().remove(PREF).apply()
    }

    /** AOSP sets these before the shutdown broadcast. Hidden, and empty while the phone stays on. */
    fun systemRequested(): Boolean = runCatching {
        val requested = prop("sys.shutdown.requested")
        val power = prop("sys.powerctl")
        requested.isNotEmpty() || power.startsWith("shutdown") || power.startsWith("reboot")
    }.getOrDefault(false)

    private fun prop(name: String): String {
        val cls = Class.forName("android.os.SystemProperties")
        val get = cls.getMethod("get", String::class.java, String::class.java)
        return get.invoke(null, name, "") as String
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences("nexus", Context.MODE_PRIVATE)
}

/** Lets go of the radios and the service while the process is still alive. Registered from the application. */
class ShutdownReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (!PhoneShutdown.isShutdown(intent.action)) return
        PhoneShutdown.mark(context)
        runCatching { context.nexus.releaseForShutdown() }
    }
}
