package nexus.android.calls

import android.telecom.Call
import nexus.android.core.FeatureName
import nexus.android.core.FeatureWire
import nexus.android.core.PHONE_MAX_TIME
import org.json.JSONArray
import org.json.JSONObject

enum class CallSource { System, App }

/** One live call, local to this phone. `source` is not sent on the wire. */
data class CallInfo(
    val callId: String,
    val state: String,
    val direction: String,
    val number: String,
    val name: String?,
    val app: String?,
    val since: Long,
    val actions: List<String>,
    val source: CallSource = CallSource.System,
)

data class CallEvent(val kind: String, val call: CallInfo)

/** Wire format and phone-call rules. Everything sent must fit the core schema in feature/phone.rs. */
object CallWire {
    private val states = listOf("idle", "ringing", "dialing", "active", "held", "ended")
    val allowedActions = listOf("answer", "decline", "end", "hold", "resume", "mute", "keypad")

    /** Keeps what the core accepts as a caller number, or empty for a hidden/restricted number. */
    fun cleanNumber(raw: String?): String {
        val text = raw?.trim().orEmpty()
        if (text.isEmpty() || text.length > 64) return ""
        if (text.none { it in '0'..'9' }) return ""
        if (!text.all { it in '0'..'9' || it in " +-().*#,;" }) return ""
        return text
    }

    fun idle(now: Long = System.currentTimeMillis()): CallInfo =
        CallInfo("idle", "idle", "incoming", "", null, null, now.coerceIn(0, PHONE_MAX_TIME), emptyList())

    fun encode(info: CallInfo, kind: String = "state"): String {
        val safeKind = if (kind == "ringing" || kind == "ended") kind else "state"
        val state = when (safeKind) {
            "ringing" -> "ringing"
            "ended" -> "ended"
            else -> info.state.takeIf { it in states } ?: "idle"
        }
        val actions = if (state == "ended" || state == "idle") emptyList()
            else info.actions.filter { it in allowedActions }.distinct()
        val array = JSONArray()
        actions.forEach(array::put)
        val body = FeatureWire.body(FeatureName.CALLS, safeKind)
            .put("callId", FeatureWire.id(info.callId).ifEmpty { "call" })
            .put("state", state)
            .put("direction", if (info.direction == "outgoing") "outgoing" else "incoming")
            .put("number", cleanNumber(info.number))
            .put("since", info.since.coerceIn(0, PHONE_MAX_TIME))
            .put("actions", array)
        info.name?.let { FeatureWire.cut(it, 256) }?.takeIf { it.isNotEmpty() }?.let { body.put("name", it) }
        info.app?.let { FeatureWire.cut(it, 256) }?.takeIf { it.isNotEmpty() }?.let { body.put("app", it) }
        return body.toString()
    }
}

/** Which controls a call offers in each state. */
object CallRules {
    val states = listOf("idle", "ringing", "dialing", "active", "held", "ended")

    fun actions(
        state: String,
        canHold: Boolean = false,
        canMute: Boolean = false,
        canAnswer: Boolean = true,
        canDecline: Boolean = true,
        canEnd: Boolean = true,
        canKeypad: Boolean = true,
    ): List<String> = when (state) {
        "ringing" -> buildList {
            if (canAnswer) add("answer")
            if (canDecline) add("decline")
        }
        "dialing" -> if (canEnd) listOf("end") else emptyList()
        "active" -> buildList {
            if (canEnd) add("end")
            if (canHold) add("hold")
            if (canMute) add("mute")
            if (canKeypad) add("keypad")
        }
        "held" -> buildList {
            if (canEnd) add("end")
            if (canHold) add("resume")
            if (canMute) add("mute")
            if (canKeypad) add("keypad")
        }
        else -> emptyList()
    }

    fun telecomState(state: Int): String = when (state) {
        Call.STATE_NEW, Call.STATE_DIALING, Call.STATE_CONNECTING, Call.STATE_SELECT_PHONE_ACCOUNT, Call.STATE_PULLING_CALL -> "dialing"
        Call.STATE_RINGING, Call.STATE_SIMULATED_RINGING -> "ringing"
        Call.STATE_ACTIVE, Call.STATE_AUDIO_PROCESSING -> "active"
        Call.STATE_HOLDING -> "held"
        Call.STATE_DISCONNECTING, Call.STATE_DISCONNECTED -> "ended"
        else -> "dialing"
    }

    fun telecomDirection(direction: Int): String =
        if (direction == Call.Details.DIRECTION_OUTGOING) "outgoing" else "incoming"
}

/** What changed between two published call states: ringing/state updates, then one explicit ended event. */
object CallEvents {
    fun between(previous: CallInfo?, next: CallInfo?): List<CallEvent> {
        if (previous == next) return emptyList()
        val out = mutableListOf<CallEvent>()
        if (previous != null && (next == null || previous.callId != next.callId)) {
            out += CallEvent("ended", previous.copy(state = "ended", actions = emptyList()))
        }
        if (next != null) {
            val kind = when {
                next.state == "ended" -> "ended"
                next.callId != previous?.callId -> if (next.state == "ringing") "ringing" else "state"
                previous.state != next.state && next.state == "ringing" -> "ringing"
                else -> "state"
            }
            out += CallEvent(kind, next)
        }
        return out
    }
}

/**
 * Merges the system dialer call (Telecom) and calls that live in other apps' call notifications.
 * The most urgent live call is the one shown on trusted computers.
 */
class CallBoard {
    private val systemCalls = LinkedHashMap<String, CallInfo>()
    private val appCalls = LinkedHashMap<String, CallInfo>()

    fun setSystemCalls(calls: List<CallInfo>) {
        systemCalls.clear()
        calls.filter { it.source == CallSource.System }.forEach { systemCalls[it.callId] = it }
    }

    fun setAppCall(call: CallInfo) {
        if (call.source != CallSource.App) return
        appCalls[call.callId] = call
    }

    fun removeAppCall(callId: String) {
        appCalls.remove(callId)
    }

    fun current(): CallInfo? = (systemCalls.values + appCalls.values)
        .minWithOrNull(compareBy<CallInfo> { priority(it.state) }.thenByDescending { it.since })

    private fun priority(state: String): Int = when (state) {
        "ringing" -> 0
        "active" -> 1
        "dialing" -> 2
        "held" -> 3
        else -> 4
    }
}
