package nexus.android.messages

import android.content.Context
import android.database.Cursor
import android.provider.Telephony.Sms
import nexus.android.core.FeatureName
import nexus.android.core.FeatureWire
import nexus.android.core.PHONE_MAX_TIME
import nexus.android.core.PhoneKey
import nexus.android.core.PhonePage
import nexus.android.core.phoneName
import org.json.JSONObject

/** Read-only SMS views. Do not mix in MMS drafts or modify read flags. */
class SmsStore(context: Context) {
    val uri = Sms.CONTENT_URI
    private val context = context.applicationContext
    private val columns = arrayOf(Sms.DATE, Sms._ID, Sms.THREAD_ID, Sms.ADDRESS, Sms.BODY, Sms.TYPE, Sms.STATUS)
    private val visible = "type IN (${Sms.MESSAGE_TYPE_INBOX},${Sms.MESSAGE_TYPE_SENT},${Sms.MESSAGE_TYPE_FAILED})"

    private fun rows(fields: Array<String>, where: String, args: Array<String>? = null,
                     order: String = "date DESC, _id DESC"): Cursor =
        context.contentResolver.query(uri, fields, where, args, order) ?: throw UnsupportedOperationException()

    private fun Cursor.key() = PhoneKey(getLong(0).coerceAtLeast(0), getLong(1).coerceAtLeast(0))
    private fun Cursor.address() = FeatureWire.id(getString(3).orEmpty())
    private fun Cursor.preview() = JSONObject()
        .put("time", getLong(0).coerceIn(0, PHONE_MAX_TIME))
        .put("address", address())
        .put("body", FeatureWire.cut(getString(4).orEmpty(), 4096))

    private fun Cursor.message(): JSONObject {
        val type = getInt(5)
        val status = if (isNull(6)) Sms.STATUS_NONE else getInt(6)
        val item = preview().put("messageId", getString(1))
            .put("direction", if (type == Sms.MESSAGE_TYPE_INBOX) "incoming" else "outgoing")
        storedState(type, status)?.let { item.put("state", it) }
        return item
    }

    fun thread(request: JSONObject, allowed: () -> Boolean): JSONObject {
        val page = PhonePage(request, FeatureName.MESSAGES, "thread")
        val thread = request.getString("threadId")
        require(thread.toLong() > 0)
        val args = mutableListOf(thread)
        val filter = page.before?.let {
            args.addAll(listOf("${it.time}", "${it.time}", "${it.id}"))
            " AND (date < ? OR (date = ? AND _id < ?))"
        }.orEmpty()
        rows(columns, "$visible AND thread_id = ?$filter", args.toTypedArray()).use {
            while (it.moveToNext() && allowed()) {
                if (it.address().isEmpty()) continue
                if (!page.add(it.key(), it.message())) break
            }
        }
        return page.response.put("threadId", thread)
    }

    fun threads(request: JSONObject, allowed: () -> Boolean): JSONObject {
        val page = PhonePage(request, FeatureName.MESSAGES, "threads")
        val unread = mutableMapOf<String, Int>()
        rows(arrayOf(Sms.THREAD_ID), "type = ${Sms.MESSAGE_TYPE_INBOX} AND read = 0").use {
            while (it.moveToNext() && allowed()) {
                val thread = it.getString(0) ?: continue
                unread[thread] = ((unread[thread] ?: 0) + 1).coerceAtMost(Int.MAX_VALUE)
            }
        }
        // Deduplicate *before* applying the cursor or older SMS resurrect threads from page one.
        val seen = hashSetOf<String>()
        rows(columns, visible).use {
            while (it.moveToNext() && allowed()) {
                val thread = it.getString(2) ?: continue
                if (!seen.add(thread) || page.before?.let { before -> !it.key().olderThan(before) } == true) continue
                val address = it.address()
                if (address.isEmpty()) continue
                val item = it.preview().put("threadId", FeatureWire.id(thread))
                    .put("unread", unread[thread] ?: 0)
                context.phoneName(address)?.let { name -> item.put("name", name) }
                if (!page.add(it.key(), item)) break
            }
        }
        return page.response
    }

    /** Establish the watermark on registration, then send only fresh inbox rows, in insertion order. */
    fun newest(): Long = rows(arrayOf(Sms._ID), "type = ${Sms.MESSAGE_TYPE_INBOX}", order = "_id DESC")
        .use { if (it.moveToFirst()) it.getLong(0) else 0 }

    fun incoming(after: Long, allowed: () -> Boolean, emit: (JSONObject) -> Unit): Long {
        var last = after
        rows(columns, "type = ${Sms.MESSAGE_TYPE_INBOX} AND _id > ?", arrayOf("${after.coerceAtLeast(0)}"), "_id ASC").use {
            while (it.moveToNext() && allowed()) {
                last = it.getLong(1)
                if (it.address().isEmpty()) continue
                val thread = FeatureWire.id(it.getString(2).orEmpty())
                if (thread.isEmpty()) continue
                emit(FeatureWire.body(FeatureName.MESSAGES, "incoming")
                    .put("threadId", thread).put("message", it.message()))
            }
        }
        return last
    }

    companion object {
        internal fun storedState(type: Int, status: Int): String? = when {
            type == Sms.MESSAGE_TYPE_FAILED -> "failed"
            type != Sms.MESSAGE_TYPE_SENT -> null
            status == Sms.STATUS_COMPLETE -> "delivered"
            status >= Sms.STATUS_FAILED -> "failed"
            else -> "sent"
        }
    }
}
