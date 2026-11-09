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
    /** Ongoing ones (music, navigation, Nexus itself) and group summaries are not news. */
    fun shares(ownPackage: String, packageName: String, ongoing: Boolean, groupSummary: Boolean, title: String, body: String): Boolean {
        if (packageName == ownPackage || ongoing || groupSummary) return false
        return title.isNotBlank() || body.isNotBlank()
    }

    /** A stable id under 128 bytes for one notification: the same post and dismiss pair on the computer. */
    fun id(key: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(key.toByteArray())
        return digest.take(16).joinToString("") { "%02x".format(it) }
    }
}

/**
 * Where the listener hands notifications. The app sets these while Nexus runs and Notifications is on
 * under Settings › Share from this phone.
 */
object NotificationRelay {
    @Volatile var onPosted: ((PhoneNotification) -> Unit)? = null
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
        val sink = NotificationRelay.onPosted ?: return
        val extras = sbn.notification.extras
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()
        val body = (extras.getCharSequence(Notification.EXTRA_BIG_TEXT) ?: extras.getCharSequence(Notification.EXTRA_TEXT))?.toString().orEmpty()
        val ongoing = sbn.isOngoing || sbn.notification.flags and Notification.FLAG_FOREGROUND_SERVICE != 0
        val summary = sbn.notification.flags and Notification.FLAG_GROUP_SUMMARY != 0
        if (!NotificationRules.shares(packageName, sbn.packageName, ongoing, summary, title, body)) return
        sink(PhoneNotification(NotificationRules.id(sbn.key), appName(sbn.packageName), title, body, sbn.postTime / 1000))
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
