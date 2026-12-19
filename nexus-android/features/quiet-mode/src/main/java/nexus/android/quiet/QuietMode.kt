package nexus.android.quiet

import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.provider.Settings
import nexus.android.core.FeatureName
import nexus.android.core.FeatureWire

/** Do not disturb on one device, and when it last changed there (unix seconds). */
data class QuietState(val on: Boolean, val since: Long) {
    fun encode(): String = FeatureWire.body(FeatureName.QUIET_MODE, "state").put("on", on).put("since", since).toString()

    companion object {
        fun decode(json: String): QuietState? {
            val body = FeatureWire.parse(json) ?: return null
            if (body.optString("kind") != "state" || !body.has("on")) return null
            return QuietState(body.optBoolean("on"), body.optLong("since").coerceAtLeast(0))
        }
    }
}

object QuietRules {
    /**
     * Whether a state another device sent is taken here: it differs, and it is not older than this
     * phone's own last change. The active mode wins when independent changes have the same timestamp.
     */
    fun takes(local: QuietState, incoming: QuietState): Boolean = incoming.on != local.on && (incoming.since > local.since || (incoming.since == local.since && incoming.on))

    /** Android's interruption filter: anything but "all" is Do Not Disturb. */
    fun quiet(filter: Int): Boolean = filter != NotificationManager.INTERRUPTION_FILTER_ALL && filter != NotificationManager.INTERRUPTION_FILTER_UNKNOWN
}

/** Reads and sets this phone's Do Not Disturb, and tells when the person changed it. */
class QuietMode(private val context: Context, private val changed: () -> Unit) {
    private var registered = false
    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = changed()
    }

    private val manager: NotificationManager? get() = context.getSystemService(NotificationManager::class.java)

    /** Android lets an app change Do Not Disturb only after the person allows it in the system settings. */
    fun allowed(): Boolean = manager?.isNotificationPolicyAccessGranted == true

    fun settings(): Intent = Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

    fun current(): Boolean = QuietRules.quiet(manager?.currentInterruptionFilter ?: NotificationManager.INTERRUPTION_FILTER_ALL)

    /** Priority only is what the quick settings tile turns on. False when Android refused. */
    fun set(on: Boolean): Boolean {
        if (!allowed()) return false
        val filter = if (on) NotificationManager.INTERRUPTION_FILTER_PRIORITY else NotificationManager.INTERRUPTION_FILTER_ALL
        return runCatching { manager?.setInterruptionFilter(filter) }.isSuccess
    }

    fun start() {
        if (registered) return
        registered = true
        context.applicationContext.registerReceiver(receiver, IntentFilter(NotificationManager.ACTION_INTERRUPTION_FILTER_CHANGED))
    }

    fun stop() {
        if (!registered) return
        registered = false
        runCatching { context.applicationContext.unregisterReceiver(receiver) }
    }
}
