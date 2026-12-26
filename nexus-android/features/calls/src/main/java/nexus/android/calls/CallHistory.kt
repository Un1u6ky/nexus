package nexus.android.calls

import android.content.Context
import android.provider.CallLog.Calls
import nexus.android.core.FeatureName
import nexus.android.core.FeatureWire
import nexus.android.core.PHONE_MAX_TIME
import nexus.android.core.PhoneKey
import nexus.android.core.PhonePage
import nexus.android.core.phoneName
import org.json.JSONObject

/** Read-only call log pages. The phone stays the source of truth. */
object CallHistory {
    val uri = Calls.CONTENT_URI

    fun page(context: Context, request: JSONObject, allowed: () -> Boolean): JSONObject {
        val page = PhonePage(request, FeatureName.CALLS, "history")
        val columns = arrayOf(Calls.DATE, Calls._ID, Calls.NUMBER, Calls.CACHED_NAME, Calls.TYPE,
            Calls.DURATION, Calls.PHONE_ACCOUNT_ID, Calls.NUMBER_PRESENTATION)
        val filter = page.before?.let { "date < ? OR (date = ? AND _id < ?)" }
        val args = page.before?.let { arrayOf("${it.time}", "${it.time}", "${it.id}") }
        val rows = context.contentResolver.query(uri, columns, filter, args, "date DESC, _id DESC")
            ?: throw UnsupportedOperationException()
        rows.use {
            while (it.moveToNext() && allowed()) {
                val type = it.getInt(4)
                val rawTime = it.getLong(0).coerceAtLeast(0)
                val key = PhoneKey(rawTime, it.getLong(1).coerceAtLeast(0))
                val visible = it.getInt(7) == Calls.PRESENTATION_ALLOWED
                val number = if (visible) phoneNumber(it.getString(2)) else ""
                val name = if (visible) {
                    it.getString(3)?.takeIf { cached -> cached.isNotBlank() }?.let { cached -> FeatureWire.cut(cached, 128) }
                        ?: context.phoneName(number)
                } else null
                val item = JSONObject().put("id", key.id.toString()).put("number", number)
                    .put("direction", if (type == Calls.OUTGOING_TYPE) "outgoing" else "incoming")
                    .put("missed", type == Calls.MISSED_TYPE).put("time", rawTime.coerceIn(0, PHONE_MAX_TIME))
                    .put("duration", it.getLong(5).coerceIn(0, Int.MAX_VALUE.toLong()))
                val sim = it.getString(6)?.takeIf { s -> s.isNotBlank() }?.let { s -> FeatureWire.cut(s, 64) }
                if (sim != null) item.put("sim", sim)
                if (name != null) item.put("name", name)
                if (!page.add(key, item)) break
            }
        }
        return page.response
    }
}

internal fun phoneNumber(raw: String?): String = CallWire.cleanNumber(raw)
