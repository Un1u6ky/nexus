package nexus.android.notifications

import android.app.Notification
import android.app.PendingIntent
import android.app.Person
import android.app.RemoteInput
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import androidx.core.app.NotificationManagerCompat
import java.security.MessageDigest

/** One phone notification, ready to go to the computers. `reply` says the app takes a typed answer. */
data class PhoneNotification(val id: String, val app: String, val title: String, val body: String, val time: Long, val reply: Boolean = false)

/** A call that lives in an app's call-style notification (WhatsApp, Telegram, a VoIP app). */
data class PhoneCallNotice(
    val id: String,
    val app: String,
    val title: String,
    val name: String?,
    val number: String?,
    val state: String,
    val actions: List<String>,
    val since: Long,
)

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

    /**
     * Whether a call notification is ringing or active. `callType` is Android's `android.callType`
     * (1 incoming, 2 ongoing, 3 screening), and older apps say it in the text or flags instead.
     */
    fun callState(
        category: String?,
        callType: Int,
        fullScreen: Boolean,
        ongoing: Boolean,
        title: String,
        body: String,
        chronometer: Boolean = false,
    ): String? {
        if (category != "call" && callType !in 1..3) return null
        return when (callType) {
            1, 3 -> "ringing"
            2 -> "active"
            else -> {
                val text = "$title $body".lowercase()
                val activeWords = listOf("ongoing call", "current call", "active call", "in a call", "в разговоре",
                    "текущий вызов", "идущий звонок")
                val ringWords = listOf("incoming call", "is calling", "ringing", "входящий вызов", "входящий звонок",
                    "звонит")
                when {
                    activeWords.any { it in text } -> "active"
                    ringWords.any { it in text } -> "ringing"
                    fullScreen -> "ringing"
                    chronometer -> "active"
                    ongoing -> "active"
                    else -> "ringing"
                }
            }
        }
    }

    /** Which call control an app notification action offers by its label. */
    fun actionKind(title: String?): String? {
        val text = title?.trim()?.lowercase().orEmpty()
        if (text.isEmpty()) return null
        return when {
            listOf("answer", "accept", "ответ", "приня").any { it in text } -> "answer"
            listOf("decline", "reject", "decline", "отклон", "отказ").any { it in text } -> "decline"
            listOf("hang up", "hangup", "hang-up", "end call", "end", "заверш", "сброс", "положить").any { it in text } -> "end"
            else -> null
        }
    }

    /** Controls a call notification can offer for its state. */
    fun callActions(state: String, hasAnswer: Boolean, hasDecline: Boolean, hasEnd: Boolean): List<String> = when (state) {
        "ringing" -> buildList {
            if (hasAnswer) add("answer")
            if (hasDecline || hasEnd) add("decline")
        }
        "active" -> if (hasEnd || hasDecline) listOf("end") else emptyList()
        else -> emptyList()
    }

    /** Whether a device gets this phone's notifications. An empty feature list means it has not said yet. */
    fun takes(trusted: Boolean, online: Boolean, platform: String, capabilities: List<String>): Boolean {
        if (!trusted || !online) return false
        if (platform.equals("ios", true) || platform.equals("android", true)) {
            return "phone-client" in capabilities && "notifications" in capabilities
        }
        return capabilities.isEmpty() || capabilities.contains("notifications")
    }

    /** A stable id under 128 bytes for one notification: the same post and dismiss pair on the computer. */
    fun id(key: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(key.toByteArray())
        return digest.take(16).joinToString("") { "%02x".format(it) }
    }
}

/**
 * The reply actions of the notifications shared now, by their Nexus id: a computer answers one with text,
 * and the phone hands the text to the app the way its own reply field does (RemoteInput).
 */
object NotificationReplies {
    private const val LIMIT = 100
    private val actions = LinkedHashMap<String, Notification.Action>()

    @Synchronized
    fun remember(id: String, action: Notification.Action?) {
        actions.remove(id)
        if (action == null) return
        actions[id] = action
        while (actions.size > LIMIT) actions.remove(actions.keys.first())
    }

    @Synchronized
    fun forget(id: String) {
        actions.remove(id)
    }

    @Synchronized
    fun has(id: String): Boolean = actions.containsKey(id)

    /** Sends the text to the app. Returns why it could not, in English, or null. */
    fun send(context: Context, id: String, text: String): String? {
        val action = synchronized(this) { actions[id] } ?: return "This notification is gone from the phone or takes no reply."
        val inputs = action.remoteInputs ?: return "This notification takes no reply."
        val results = Bundle()
        inputs.forEach { results.putCharSequence(it.resultKey, text) }
        val intent = Intent()
        RemoteInput.addResultsToIntent(inputs, intent, results)
        return try {
            action.actionIntent.send(context, 0, intent)
            null
        } catch (_: PendingIntent.CanceledException) {
            forget(id)
            "The app no longer takes a reply to this notification."
        }
    }

    /** The action an app offers for a typed answer: one with a free-text input. */
    fun replyAction(notification: Notification): Notification.Action? =
        notification.actions?.firstOrNull { action ->
            action.actionIntent != null && action.remoteInputs?.any { it.allowFreeFormInput } == true
        }
}

/**
 * The Answer/Decline/Hang up actions of call notifications, remembered by their Nexus id. A phone
 * notification is the only control a computer has for a call inside another app.
 */
object NotificationCallActions {
    private data class Actions(val answer: PendingIntent?, val decline: PendingIntent?, val end: PendingIntent?)
    private val actions = LinkedHashMap<String, Actions>()

    @Suppress("DEPRECATION")
    private fun pending(notification: Notification, key: String): PendingIntent? = runCatching {
        (notification.extras.getParcelable(key) as? PendingIntent)
    }.getOrNull()

    /** Remembers the notification's actions and returns the controls offered in this state. */
    @Synchronized
    fun remember(id: String, notification: Notification, state: String): List<String> {
        var answer = pending(notification, "android.answerIntent")
        var decline = pending(notification, "android.declineIntent")
        var end = pending(notification, "android.hangUpIntent")
        notification.actions?.forEach { action ->
            val intent = action.actionIntent
            if (intent == null) return@forEach
            when (NotificationRules.actionKind(action.title?.toString())) {
                "answer" -> if (answer == null) answer = intent
                "decline" -> if (decline == null) decline = intent
                "end" -> if (end == null) end = intent
            }
        }
        actions[id] = Actions(answer, decline, end)
        return NotificationRules.callActions(state, answer != null, decline != null, end != null)
    }

    @Synchronized
    fun forget(id: String): Boolean = actions.remove(id) != null

    /** Null when the app action was fired; otherwise an error reason. */
    fun perform(context: Context, id: String, action: String): String? {
        val intent = synchronized(this) {
            val set = actions[id]
            when (action) {
                "answer" -> set?.answer
                "decline" -> set?.decline ?: set?.end
                "end" -> set?.end ?: set?.decline
                else -> null
            }
        } ?: return "unavailable"
        return try {
            intent.send(context, 0, null)
            null
        } catch (_: PendingIntent.CanceledException) {
            forget(id)
            "unavailable"
        } catch (_: Exception) {
            "unavailable"
        }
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

    /** Call notifications (calls in apps). Kept apart from shared notifications, since Calls has its own switch. */
    @Volatile var onCallPosted: ((PhoneCallNotice) -> Unit)? = null
        set(value) {
            field = value
            if (value != null) {
                val replay = synchronized(callLock) {
                    val copy = earlyCalls.toList()
                    earlyCalls.clear()
                    copy
                }
                replay.forEach(value)
            }
        }
    @Volatile var onCallRemoved: ((String) -> Unit)? = null
    private val callLock = Any()
    private val earlyCalls = ArrayDeque<PhoneCallNotice>()

    fun postCall(item: PhoneCallNotice) {
        val sink = onCallPosted
        if (sink != null) {
            sink(item)
            return
        }
        synchronized(callLock) {
            earlyCalls.removeAll { it.id == item.id }
            earlyCalls.addLast(item)
            while (earlyCalls.size > 8) earlyCalls.removeFirst()
        }
    }

    fun removeCall(id: String) {
        val sink = onCallRemoved
        if (sink != null) {
            sink(id)
            return
        }
        synchronized(callLock) { earlyCalls.removeAll { it.id == id } }
    }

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
        val callType = extras.getInt("android.callType", 0)
        val fullScreen = sbn.notification.fullScreenIntent != null
        val call = NotificationRules.incomingCall(sbn.notification.category, callType, fullScreen)
        observeCall(sbn, extras, title, body, callType, fullScreen)
        if (!NotificationRules.shares(packageName, sbn.packageName, ongoing, summary, title, body, call)) return
        val id = NotificationRules.id(sbn.key)
        // A ringing call is answered on the phone, not with text.
        val reply = if (call) null else NotificationReplies.replyAction(sbn.notification)
        NotificationReplies.remember(id, reply)
        NotificationRelay.post(PhoneNotification(id, appName(sbn.packageName), title, body, sbn.postTime / 1000, reply != null))
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification) {
        val id = NotificationRules.id(sbn.key)
        NotificationReplies.forget(id)
        if (NotificationCallActions.forget(id)) NotificationRelay.removeCall(id)
        NotificationRelay.onRemoved?.invoke(id)
    }

    @Suppress("DEPRECATION")
    private fun observeCall(sbn: StatusBarNotification, extras: Bundle, title: String, body: String, callType: Int, fullScreen: Boolean) {
        if (sbn.packageName == packageName) return
        if (sbn.notification.flags and Notification.FLAG_GROUP_SUMMARY != 0) return
        val ongoing = sbn.isOngoing || sbn.notification.flags and Notification.FLAG_FOREGROUND_SERVICE != 0
        val state = NotificationRules.callState(
            sbn.notification.category, callType, fullScreen, ongoing, title, body,
            extras.getBoolean("android.showChronometer", false),
        ) ?: return
        val id = NotificationRules.id(sbn.key)
        val app = appName(sbn.packageName)
        val actions = NotificationCallActions.remember(id, sbn.notification, state)
        val person = if (Build.VERSION.SDK_INT >= 28) runCatching {
            extras.getParcelable("android.callPerson") as? Person
        }.getOrNull() else null
        val personName = person?.name?.toString()?.takeIf { it.isNotBlank() }
        val uri = person?.uri?.takeIf { it.startsWith("tel:", ignoreCase = true) }
        val number = when {
            uri != null -> android.net.Uri.decode(uri.substring(4).substringBefore('?'))
            title.any { it.isDigit() } -> title
            else -> null
        }
        val name = personName ?: title.takeIf { it.isNotBlank() } ?: app
        NotificationRelay.postCall(PhoneCallNotice(id, app, title, name, number, state, actions, sbn.postTime))
    }

    @Suppress("DEPRECATION")
    private fun appName(name: String): String = runCatching {
        val info = packageManager.getApplicationInfo(name, 0)
        packageManager.getApplicationLabel(info).toString()
    }.getOrDefault(name)
}
