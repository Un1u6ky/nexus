package nexus.android.messages

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.telephony.SmsManager
import android.telephony.SmsMessage
import java.util.UUID
import nexus.android.core.FeatureWire
import org.json.JSONObject

internal data class SmsRequest(val id: String, val number: String, val body: String) {
    companion object {
        fun parse(json: JSONObject): SmsRequest {
            val id = json.getString("requestId")
            require(id.isNotBlank() && FeatureWire.id(id) == id)
            val recipients = json.getJSONArray("recipients")
            require(recipients.length() == 1)
            val address = recipients.getString(0)
            require(address.length <= 64 && address.all { it in "0123456789 +-()." })
            val number = address.filter { it in "0123456789+" }
            require(number.matches(Regex("\\+?[0-9]+")))
            val body = json.getString("body")
            require(body.isNotBlank() && body.encodeToByteArray().size <= 4096)
            return SmsRequest(id, number, body)
        }
    }
}

/** Sent and delivery callbacks may race, repeat, or never arrive. */
internal class SmsProgress(private val parts: Int) {
    private val sent = mutableSetOf<Int>()
    private val delivered = mutableSetOf<Int>()
    var state: String? = null
        private set

    fun record(part: Int, delivery: Boolean, success: Boolean): String? {
        if (part !in 0 until parts || state == "failed" || state == "delivered") return null
        if (success) (if (delivery) delivered else sent).add(part)
        val next = when {
            !success -> "failed"
            sent.size < parts -> null
            delivered.size == parts -> "delivered"
            else -> "sent"
        }
        if (next == state) return null
        state = next
        return next
    }
}

/** Explicit, non-exported target. Only Android gets the random PendingIntent for each part. */
class SmsReceipt : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val path = intent.data?.pathSegments ?: return
        if (path.size != 3) return
        val part = path[1].toIntOrNull() ?: return
        val delivery = path[2] == "delivery"
        val success = if (!delivery) resultCode == Activity.RESULT_OK else {
            // A successful broadcast alone says nothing about delivery. Ignore missing/temporary reports.
            val pdu = intent.getByteArrayExtra("pdu") ?: return
            val format = intent.getStringExtra("format") ?: return
            val report = runCatching { SmsMessage.createFromPdu(pdu, format) }.getOrNull() ?: return
            if (!report.isStatusReportMessage || resultCode != Activity.RESULT_OK) return
            when (report.status) {
                0 -> true
                in 64..127 -> false
                else -> return
            }
        }
        SmsSender.receipt(path[0], part, delivery, success)
    }
}

/** Main-thread ownership. Keep only opaque ids and status while awaiting the carrier. */
object SmsSender {
    private data class Pending(val peer: UUID, val id: String, val progress: SmsProgress, val report: (String) -> Unit)
    private val pending = mutableMapOf<String, Pending>()
    private val recent = linkedMapOf<Pair<UUID, String>, SmsProgress>()

    internal fun receipt(token: String, part: Int, delivery: Boolean, success: Boolean) {
        val entry = pending[token] ?: return
        val state = entry.progress.record(part, delivery, success) ?: return
        entry.report(state)
        if (state != "sent") pending.remove(token)
    }

    fun cancel(peer: UUID? = null) {
        pending.entries.removeAll { peer == null || it.value.peer == peer }
    }

    @Suppress("DEPRECATION")
    fun send(context: Context, peer: UUID, json: JSONObject, report: (String) -> Unit) {
        val request = SmsRequest.parse(json)
        val key = peer to request.id
        recent[key]?.let {
            it.state?.let(report)
            return
        }
        check(pending.size < 256)
        val manager = if (Build.VERSION.SDK_INT >= 31) context.getSystemService(SmsManager::class.java)
            ?: throw UnsupportedOperationException() else SmsManager.getDefault()
        val parts = manager.divideMessage(request.body)
        check(parts.isNotEmpty())
        val token = UUID.randomUUID().toString()
        fun callbacks(kind: String): ArrayList<PendingIntent> = parts.indices.mapTo(arrayListOf()) { index ->
            val intent = Intent(context, SmsReceipt::class.java)
                .setData(Uri.parse("nexus-sms://receipt/$token/$index/$kind"))
            // Only delivery needs mutable extras (the status report PDU).
            val mode = if (kind == "sent") PendingIntent.FLAG_IMMUTABLE
                else if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
            PendingIntent.getBroadcast(context, 0, intent, mode)
        }
        val progress = SmsProgress(parts.size)
        val sent = callbacks("sent")
        val delivery = callbacks("delivery")
        pending[token] = Pending(peer, request.id, progress, report)
        try {
            manager.sendMultipartTextMessage(request.number, null, parts, sent, delivery)
        } catch (error: Throwable) {
            pending.remove(token)
            throw error
        }
        recent[key] = progress
        if (recent.size > 512) recent.remove(recent.keys.first())
        Handler(Looper.getMainLooper()).postDelayed({ pending.remove(token) }, 86_400_000L)
    }
}
