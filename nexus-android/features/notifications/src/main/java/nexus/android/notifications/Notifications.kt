package nexus.android.notifications

import android.app.Notification
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import androidx.core.app.NotificationManagerCompat
import java.security.MessageDigest

/** One phone notification, ready to go to the computers. */
data class PhoneNotification(val id: String, val app: String, val title: String, val body: String, val time: Long)

/** Which notifications go to a computer. Pure rules, so they can be tested. */
object NotificationRules {
    /**
     * Ongoing ones (music, navigation, Nexus itself) and group summaries are not news. A ringing call is
     * ongoing too, and it is news: the computer shows who calls.
     */
    fun shares(ownPackage: String, packageName: String, ongoing: Boolean, groupSummary: Boolean, title: String, body: String, incomingCall: Boolean = false): Boolean {
        if (packageName == ownPackage || groupSummary) return false
        if (ongoing && !incomingCall) return false
        return title.isNotBlank() || body.isNotBlank()
    }

    /**
     * Whether a notification is a call that rings now. `callType` is what a call-style notification says
     * (1 incoming, 2 ongoing, 3 screening, 0 when the app does not say); a ringing call from an older
     * dialer has no type and opens full screen.
     */
    fun incomingCall(category: String?, callType: Int, fullScreen: Boolean): Boolean {
        if (category != "call") return false
        return callType == 1 || (callType == 0 && fullScreen)
    }

    /** Whether a device gets this phone's notifications. An empty feature list means it has not said yet. */
    fun takes(trusted: Boolean, online: Boolean, platform: String, capabilities: List<String>): Boolean {
        if (!trusted || !online) return false
        if (platform.equals("ios", true) || platform.equals("android", true)) return false
        return capabilities.isEmpty() || capabilities.contains("notifications")
    }

    /** A stable id under 128 bytes for one notification: the same post and dismiss pair on the computer. */
    fun id(key: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(key.toByteArray())
        return digest.take(16).joinToString("") { "%02x".format(it) }
    }
}

/**
 * Notifications that came while nothing could take them: Nexus was still starting, or no computer was in sight.
 * They go out when one shows up, unless they are old news by then.
 */
class NotificationBacklog(private val limit: Int = 20, private val maxAgeSeconds: Long = 120) {
    private val held = ArrayDeque<PhoneNotification>()

    @Synchronized
    fun add(item: PhoneNotification) {
        held.removeAll { it.id == item.id }
        held.addLast(item)
        while (held.size > limit) held.removeFirst()
    }

    @Synchronized
    fun remove(id: String) {
        held.removeAll { it.id == id }
    }

    /** Everything still fresh at `now` (seconds), oldest first. The backlog is empty after. */
    @Synchronized
    fun take(now: Long): List<PhoneNotification> {
        val fresh = held.filter { now - it.time <= maxAgeSeconds }
        held.clear()
        return fresh
    }
}

/**
 * Where the listener hands notifications. The app sets these while Nexus runs and Notifications is on
 * under Settings › Share from this phone.
 */
object NotificationRelay {
    @Volatile var onPosted: ((PhoneNotification) -> Unit)? = null
        set(value) {
            field = value
            if (value != null) early.take(System.currentTimeMillis() / 1000).forEach(value)
        }
    /** What Android posted before the app set `onPosted`. */
    private val early = NotificationBacklog()

    fun post(item: PhoneNotification) {
        val sink = onPosted
        if (sink != null) sink(item) else early.add(item)
    }
    @Volatile var onRemoved: ((String) -> Unit)? = null
    /** Called when Android binds the listener while the app process had not started Nexus yet. */
    @Volatile var onBind: (() -> Unit)? = null

    fun granted(context: Context): Boolean =
        NotificationManagerCompat.getEnabledListenerPackages(context).contains(context.packageName)

    /** The system page where the person lets Nexus read notifications. */
    fun settings(context: Context): Intent {
        val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS)
            .putExtra(Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME, ComponentName(context, NexusNotificationListener::class.java).flattenToString())
        val fallback = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
        val usable = intent.resolveActivity(context.packageManager) != null
        return (if (usable) intent else fallback).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
}

/** Reads the phone's notifications for trusted computers. Android shows the person this access in Settings. */
class NexusNotificationListener : NotificationListenerService() {
    override fun onListenerConnected() {
        NotificationRelay.onBind?.invoke()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        val extras = sbn.notification.extras
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()
        val body = (extras.getCharSequence(Notification.EXTRA_BIG_TEXT) ?: extras.getCharSequence(Notification.EXTRA_TEXT))?.toString().orEmpty()
        val ongoing = sbn.isOngoing || sbn.notification.flags and Notification.FLAG_FOREGROUND_SERVICE != 0
        val summary = sbn.notification.flags and Notification.FLAG_GROUP_SUMMARY != 0
        val call = NotificationRules.incomingCall(sbn.notification.category, extras.getInt("android.callType", 0), sbn.notification.fullScreenIntent != null)
        if (!NotificationRules.shares(packageName, sbn.packageName, ongoing, summary, title, body, call)) return
        NotificationRelay.post(PhoneNotification(NotificationRules.id(sbn.key), appName(sbn.packageName), title, body, sbn.postTime / 1000))
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification) {
        NotificationRelay.onRemoved?.invoke(NotificationRules.id(sbn.key))
    }

    @Suppress("DEPRECATION")
    private fun appName(name: String): String = runCatching {
        val info = packageManager.getApplicationInfo(name, 0)
        packageManager.getApplicationLabel(info).toString()
    }.getOrDefault(name)
}
