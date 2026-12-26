package nexus.android.core

import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

// Feature messages (NXS1 FEATURE_MESSAGE, 0x0401). The Rust core checks every message against the same schema
// before it sends or delivers it, see nexus-core/docs/protocol.md. The fields and limits match FeatureWire.swift
// on Mac and iPhone and FeatureWire.cs on Windows.

object FeatureName {
    const val HANDOFF = "handoff"
    const val NOTIFICATIONS = "notifications"
    const val CALLS = "calls"
    const val MESSAGES = "messages"
    const val REMOTE_INPUT = "remote-input"
    const val DEVICE_CONTROL = "device-control"
    const val MEDIA_CONTROL = "media-control"
    const val PRESENCE = "presence"
    const val PHOTOS = "photos"
    const val CONTACTS = "contacts"
    const val CALENDAR = "calendar"
    /** The sound stream between a computer and a phone. Its own TLS connection, not a feature message. */
    const val MEDIA_STREAMING = "media-streaming"
    /** Do not disturb, kept the same on this phone and a Linux computer. */
    const val QUIET_MODE = "quiet-mode"
    /** This phone shares call state, controls calls, and serves its call log. */
    const val CALLS_REMOTE = "calls-remote"
    /** This phone serves SMS threads and sends SMS. */
    const val MESSAGES_SYNC = "messages-sync"

    val all = listOf(HANDOFF, NOTIFICATIONS, CALLS, MESSAGES, REMOTE_INPUT, DEVICE_CONTROL, MEDIA_CONTROL, PRESENCE, PHOTOS, CONTACTS, CALENDAR, MEDIA_STREAMING, QUIET_MODE, CALLS_REMOTE, MESSAGES_SYNC)
}

data class FeatureEnvelope(val feature: String, val kind: String, val requestId: String?)

object FeatureWire {
    fun envelope(json: String): FeatureEnvelope? = parse(json)?.let { body ->
        val feature = body.optString("feature")
        val kind = body.optString("kind")
        if (feature.isEmpty() || kind.isEmpty()) null else FeatureEnvelope(feature, kind, body.text("requestId"))
    }

    fun parse(json: String): JSONObject? = runCatching { JSONObject(json) }.getOrNull()

    /** A short random id that ties a reply to its request. */
    fun requestId(): String = UUID.randomUUID().toString().replace("-", "").take(12)

    fun now(): Long = System.currentTimeMillis() / 1000

    fun body(feature: String, kind: String): JSONObject = JSONObject().put("feature", feature).put("kind", kind)

    fun error(feature: String, requestId: String?, reason: String): String =
        body(feature, "error").apply { if (requestId != null) put("requestId", requestId) }.put("reason", cut(reason, 512)).toString()

    /** The core counts limits in UTF-8 bytes. Cuts at a whole character, so Russian text fits too. */
    fun cut(text: String, maxBytes: Int): String {
        if (text.encodeToByteArray().size <= maxBytes) return text
        var bytes = 0
        val out = StringBuilder()
        var index = 0
        while (index < text.length) {
            val code = text.codePointAt(index)
            val size = when {
                code < 0x80 -> 1
                code < 0x800 -> 2
                code < 0x10000 -> 3
                else -> 4
            }
            if (bytes + size > maxBytes) break
            out.appendCodePoint(code)
            bytes += size
            index += Character.charCount(code)
        }
        return out.toString()
    }

    /** An id the core takes: not empty, at most 128 bytes, no control characters. */
    fun id(text: String): String = cut(text.filterNot { it.isISOControl() }, 128)
}

/** A string field, or null when it is missing or JSON null. */
fun JSONObject.text(name: String): String? = if (has(name) && !isNull(name)) optString(name) else null

fun JSONObject.strings(name: String): List<String> {
    val array = optJSONArray(name) ?: return emptyList()
    return (0 until array.length()).mapNotNull { index -> array.opt(index) as? String }
}

// Activity handoff

object Handoff {
    val schemes = listOf("http", "https", "mailto", "tel", "sms")

    /** A link the other side will open, or null when the text is not one. A bare host gets https. */
    fun link(text: String): String? {
        val trimmed = text.trim()
        if (trimmed.isEmpty() || trimmed.contains(' ') || trimmed.contains('\n') || trimmed.encodeToByteArray().size > 8192) return null
        val colon = trimmed.indexOf(':')
        if (colon > 0) {
            val scheme = trimmed.substring(0, colon).lowercase()
            if (scheme.all { it.isLetterOrDigit() || it == '+' || it == '-' || it == '.' }) {
                if (scheme !in schemes) return null
                if (scheme == "http" || scheme == "https") {
                    val rest = trimmed.substring(colon + 1)
                    if (!rest.startsWith("//") || rest.length <= 2) return null
                    return trimmed
                }
                return if (trimmed.length > colon + 1) trimmed else null
            }
        }
        if (trimmed.contains('.')) {
            val host = trimmed.substringBefore('/').substringBefore('?')
            if (host.contains('.') && !host.startsWith('.') && !host.endsWith('.') && host.all { it.isLetterOrDigit() || it == '.' || it == '-' || it == ':' }) {
                return "https://$trimmed"
            }
        }
        return null
    }

    /** The message for what the person typed or shared: a link when it is one, plain text otherwise. */
    fun message(typed: String): String? {
        val trimmed = typed.trim()
        if (trimmed.isEmpty()) return null
        val body = FeatureWire.body(FeatureName.HANDOFF, "open")
        val url = link(trimmed)
        if (url != null) body.put("url", url) else body.put("text", FeatureWire.cut(trimmed, 60_000))
        return body.toString()
    }
}

// Notifications

object NotificationWire {
    /** `reply` says the computer may answer this notification with text. */
    fun post(id: String, app: String, title: String, body: String, time: Long = FeatureWire.now(), reply: Boolean = false): String =
        FeatureWire.body(FeatureName.NOTIFICATIONS, "post")
            .put("id", FeatureWire.id(id))
            .put("app", FeatureWire.cut(app, 128))
            .put("title", FeatureWire.cut(title.ifBlank { app.ifBlank { "Notification" } }, 256))
            .put("body", FeatureWire.cut(body, 4096))
            .put("time", time)
            .apply { if (reply) put("reply", true) }
            .toString()

    fun dismiss(id: String): String = FeatureWire.body(FeatureName.NOTIFICATIONS, "dismiss").put("id", FeatureWire.id(id)).toString()

    /** A computer's answer to a notification: its id and the text. Null when it is not one. */
    fun reply(json: String): Pair<String, String>? {
        val body = FeatureWire.parse(json) ?: return null
        if (body.optString("feature") != FeatureName.NOTIFICATIONS || body.optString("kind") != "reply") return null
        val id = body.optString("id")
        val text = body.optString("text")
        if (id.isEmpty() || text.isBlank()) return null
        return id to text
    }
}

// Calls and messages

data class CallDial(val number: String, val name: String?)

object Calls {
    fun decode(json: String): CallDial? {
        val body = FeatureWire.parse(json) ?: return null
        val number = body.text("number") ?: return null
        return CallDial(number, body.text("name"))
    }

    /** Keeps the characters a phone dialer understands, or null when no digit is left. */
    fun clean(text: String): String? {
        var raw = text.trim()
        for (prefix in listOf("tel://", "tel:", "sms://", "sms:")) {
            if (raw.lowercase().startsWith(prefix)) {
                raw = raw.substring(prefix.length)
                break
            }
        }
        raw = runCatching { java.net.URLDecoder.decode(raw.replace("+", "%2B"), "UTF-8") }.getOrDefault(raw)
        raw = raw.substringBefore('?')
        val kept = raw.filter { it.code < 128 && (it.isDigit() || it in " +-().*#,;") }.trim()
        if (kept.none { it.isDigit() } || kept.length > 64) return null
        return kept
    }
}

data class MessageCompose(val recipients: List<String>, val body: String)

object Messages {
    fun decode(json: String): MessageCompose? {
        val body = FeatureWire.parse(json) ?: return null
        val recipients = body.strings("recipients").take(20)
        val text = body.optString("body").take(4096)
        if (recipients.isEmpty() && text.isEmpty()) return null
        return MessageCompose(recipients, text)
    }

    /** The smsto: address for the Messages app: the numbers joined with commas. */
    fun address(message: MessageCompose): String = "smsto:" + message.recipients.joinToString(",") { it.trim() }
}

// Device control and media control

object Control {
    val deviceActions = listOf("lock", "sleep", "display-sleep", "shutdown", "volume-up", "volume-down", "mute", "set-volume")
    val mediaActions = listOf("play-pause", "next", "previous")

    fun command(feature: String, action: String, value: Double? = null): String =
        FeatureWire.body(feature, "command").put("action", action).apply { if (value != null) put("value", value.coerceIn(0.0, 1.0)) }.toString()

    fun stateRequest(): String = FeatureWire.body(FeatureName.DEVICE_CONTROL, "state-request").toString()
}

/** What the controlled computer can do now, and its volume from 0 to 1. */
data class ControlState(val volume: Double?, val muted: Boolean?, val actions: List<String>) {
    companion object {
        fun decode(json: String): ControlState? {
            val body = FeatureWire.parse(json) ?: return null
            if (body.optString("kind") != "state") return null
            val volume = if (body.has("volume") && !body.isNull("volume")) body.optDouble("volume").coerceIn(0.0, 1.0) else null
            val muted = if (body.has("muted") && !body.isNull("muted")) body.optBoolean("muted") else null
            return ControlState(volume, muted, body.strings("actions"))
        }
    }
}

// Presence

enum class PresenceKind(val wire: String) {
    Active("active"),
    Idle("idle"),
    Locked("locked"),
    Background("background");

    companion object {
        fun of(wire: String): PresenceKind? = entries.firstOrNull { it.wire == wire }
    }
}

data class PresenceState(val state: PresenceKind, val since: Long) {
    fun encode(): String = FeatureWire.body(FeatureName.PRESENCE, "state").put("state", state.wire).put("since", since).toString()

    companion object {
        fun decode(json: String): PresenceState? {
            val body = FeatureWire.parse(json) ?: return null
            val state = PresenceKind.of(body.optString("state")) ?: return null
            return PresenceState(state, body.optLong("since"))
        }
    }
}

// Lists: photos, contacts, and the calendar

data class ListRequest(val requestId: String, val offset: Int, val limit: Int) {
    companion object {
        fun decode(json: String): ListRequest? {
            val body = FeatureWire.parse(json) ?: return null
            val id = body.text("requestId") ?: return null
            return ListRequest(id, body.optInt("offset").coerceAtLeast(0), body.optInt("limit", 50).coerceIn(1, 200))
        }
    }
}

data class IdsRequest(val requestId: String, val ids: List<String>) {
    companion object {
        fun decode(json: String): IdsRequest? {
            val body = FeatureWire.parse(json) ?: return null
            val id = body.text("requestId") ?: return null
            return IdsRequest(id, body.strings("ids").take(60))
        }
    }
}

data class CalendarRequest(val requestId: String, val from: Long, val to: Long) {
    companion object {
        /** At most 62 days, like the other apps. */
        fun decode(json: String): CalendarRequest? {
            val body = FeatureWire.parse(json) ?: return null
            val id = body.text("requestId") ?: return null
            val from = body.optLong("from").coerceAtLeast(0)
            val to = body.optLong("to").coerceIn(from, from + 62L * 86_400)
            return CalendarRequest(id, from, to)
        }
    }
}

/** Splits encoded items into pages that each fit in one 64 KiB frame with room to spare. */
object FeaturePaging {
    const val FRAME_BUDGET = 56_000

    fun pages(items: List<JSONObject>, limit: Int = 200): List<List<JSONObject>> {
        val pages = mutableListOf<List<JSONObject>>()
        var current = mutableListOf<JSONObject>()
        var size = 0
        for (item in items) {
            val bytes = item.toString().encodeToByteArray().size
            if (current.isNotEmpty() && (size + bytes > FRAME_BUDGET || current.size >= limit)) {
                pages += current
                current = mutableListOf()
                size = 0
            }
            current += item
            size += bytes + 1
        }
        if (current.isNotEmpty() || pages.isEmpty()) pages += current
        return pages
    }

    fun array(items: List<JSONObject>): JSONArray = JSONArray().apply { items.forEach { put(it) } }
}
