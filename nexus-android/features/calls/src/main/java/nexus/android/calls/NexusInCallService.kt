package nexus.android.calls

import android.content.Intent
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.telecom.Call
import android.telecom.InCallService
import java.util.UUID
import nexus.android.core.FeatureWire
import nexus.android.core.PHONE_MAX_TIME
import nexus.android.core.phoneName

/**
 * Android Telecom binding for the system dialer's calls. The service only observes calls and forwards
 * commands from trusted computers through the telecom Call API; it never takes over the dialer UI.
 */
class NexusInCallService : InCallService() {
    private val main = Handler(Looper.getMainLooper())
    private val callIds = HashMap<Call, String>()
    private val callbacks = HashMap<Call, Call.Callback>()
    private val firstSeen = HashMap<String, Long>()

    override fun onBind(intent: Intent?): IBinder? {
        val binder = super.onBind(intent)
        SystemCallSource.attach(this)
        return binder
    }

    override fun onUnbind(intent: Intent?): Boolean {
        detach()
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        detach()
        super.onDestroy()
    }

    private fun detach() {
        callbacks.forEach { (call, callback) -> runCatching { call.unregisterCallback(callback) } }
        callbacks.clear()
        callIds.clear()
        firstSeen.clear()
        SystemCallSource.detach(this)
    }

    override fun onCallAdded(call: Call) {
        if (!callIds.containsKey(call)) callIds[call] = "sys-" + UUID.randomUUID().toString()
        if (!callbacks.containsKey(call)) {
            val callback = object : Call.Callback() {
                override fun onStateChanged(call: Call, state: Int) = publish()
                override fun onDetailsChanged(call: Call, details: Call.Details?) = publish()
                override fun onParentChanged(call: Call, parent: Call?) = publish()
                override fun onCallDestroyed(call: Call) = publish()
            }
            callbacks[call] = callback
            runCatching { call.registerCallback(callback, main) }
        }
        publish()
    }

    override fun onCallRemoved(call: Call) {
        callbacks.remove(call)?.let { callback -> runCatching { call.unregisterCallback(callback) } }
        callIds.remove(call)?.let(firstSeen::remove)
        publish()
    }

    override fun onCallAudioStateChanged(callAudioState: android.telecom.CallAudioState?) = publish()

    internal fun snapshot(): List<CallInfo> {
        val live = LinkedHashSet<Call>()
        runCatching { calls }.getOrNull()?.let(live::addAll)
        live.addAll(callbacks.keys)
        return live.mapNotNull { call -> runCatching { snapshotOf(call) }.getOrNull() }
    }

    private fun snapshotOf(call: Call): CallInfo? {
        val state = CallRules.telecomState(call.state)
        if (state == "ended") return null
        val details = call.details ?: return null
        val id = callIds.getOrPut(call) { "sys-" + UUID.randomUUID().toString() }
        val number = CallWire.cleanNumber(details.handle?.let { uri ->
            if (uri.scheme.equals("tel", true)) uri.schemeSpecificPart else null
        })
        val display = details.callerDisplayName?.takeIf { it.isNotBlank() }
            ?: runCatching { details.contactDisplayName }.getOrNull()?.takeIf { it.isNotBlank() }
            ?: contextPhoneName(number)
        val name = display?.let { FeatureWire.cut(it, 256) }
        val canHold = details.can(Call.Details.CAPABILITY_HOLD) && details.can(Call.Details.CAPABILITY_SUPPORT_HOLD)
        val canMute = details.can(Call.Details.CAPABILITY_MUTE) && runCatching { callAudioState != null }.getOrDefault(false)
        val direction = CallRules.telecomDirection(details.callDirection)
        val actions = CallRules.actions(state, canHold = canHold, canMute = canMute)
        val created = details.creationTimeMillis
        val connected = if (created > 0) created else details.connectTimeMillis
        val since = if (connected > 0) connected else firstSeen.getOrPut(id) { System.currentTimeMillis() }
        return CallInfo(
            callId = id,
            state = state,
            direction = direction,
            number = number,
            name = name,
            app = null,
            since = since.coerceIn(0, PHONE_MAX_TIME),
            actions = actions,
            source = CallSource.System,
        )
    }

    private fun contextPhoneName(number: String): String? =
        if (number.isBlank()) null else runCatching { phoneName(number) }.getOrNull()

    private fun publish() {
        SystemCallSource.publish(snapshot())
    }

    /** Null when the command was handed to Telecom; otherwise an error reason for the result message. */
    internal fun command(callId: String, action: String, value: String?): String? {
        val call = callIds.entries.firstOrNull { it.value == callId }?.key ?: return "unavailable"
        return try {
            when (action) {
                "answer" -> {
                    call.answer(0)
                    null
                }
                "decline" -> {
                    @Suppress("DEPRECATION")
                    call.reject(false, null)
                    null
                }
                "end" -> {
                    call.disconnect()
                    null
                }
                "hold" -> {
                    call.hold()
                    null
                }
                "resume" -> {
                    call.unhold()
                    null
                }
                "mute" -> {
                    val on = when (value) {
                        "true" -> true
                        "false" -> false
                        else -> return "unavailable"
                    }
                    setMuted(on)
                    null
                }
                "keypad" -> {
                    val key = value?.takeIf { it.length == 1 && it[0] in "0123456789*#ABCD" }?.get(0)
                        ?: return "unavailable"
                    call.playDtmfTone(key)
                    main.postDelayed({ runCatching { call.stopDtmfTone() } }, 250)
                    null
                }
                else -> "unavailable"
            }
        } catch (_: SecurityException) {
            "permission"
        } catch (_: Exception) {
            "unavailable"
        }
    }
}

/** The bridge between the Telecom call service and FeatureHub, kept off static Android objects. */
object SystemCallSource {
    private var service: NexusInCallService? = null
    private var latest: List<CallInfo> = emptyList()

    @Volatile var onChange: ((List<CallInfo>) -> Unit)? = null
    /** Called when Android binds the in-call service, so background work can start Nexus. */
    @Volatile var onServiceBound: (() -> Unit)? = null

    internal fun attach(service: NexusInCallService) {
        this.service = service
        onServiceBound?.invoke()
        publish(service.snapshot())
    }

    internal fun detach(service: NexusInCallService) {
        if (this.service === service) {
            this.service = null
            publish(emptyList())
        }
    }

    internal fun publish(calls: List<CallInfo>) {
        latest = calls
        onChange?.invoke(calls)
    }

    fun snapshot(): List<CallInfo> = service?.let { runCatching { it.snapshot() }.getOrNull() } ?: latest

    /** Null when handed to Telecom; else an error reason. Main thread. */
    fun command(callId: String, action: String, value: String?): String? =
        service?.command(callId, action, value) ?: "unavailable"
}
