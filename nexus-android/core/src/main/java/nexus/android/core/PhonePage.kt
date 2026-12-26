package nexus.android.core

import android.content.Context
import android.net.Uri
import android.provider.ContactsContract.PhoneLookup
import org.json.JSONArray
import org.json.JSONObject

/** Largest timestamp the desktop date/time APIs and the core schema accept. */
const val PHONE_MAX_TIME = 253_402_300_799_999L

/** Stable newest-first ordering even for records with the same millisecond timestamp. */
data class PhoneKey(val time: Long, val id: Long) {
    override fun toString() = "$time:$id"

    fun olderThan(other: PhoneKey) = time < other.time || time == other.time && id < other.id

    companion object {
        fun parse(value: String): PhoneKey {
            val parts = value.split(':')
            require(parts.size == 2)
            return PhoneKey(parts[0].toLong(), parts[1].toLong()).also { require(it.time >= 0 && it.id >= 0) }
        }
    }
}

/** Leave room for the envelope, escaped request id and cursor within MAX_CONTROL (64 KiB). */
class PhonePage(request: JSONObject, feature: String, kind: String) {
    val before = request.text(if (kind == "thread") "before" else "cursor")?.let(PhoneKey::parse)
    private val limit = request.getInt("limit").also { require(it in 1..200) }
    private val items = JSONArray()
    private var bytes = 0
    private var last: PhoneKey? = null
    val response = FeatureWire.body(feature, kind).put("requestId", request.getString("requestId")).put("items", items)

    fun add(key: PhoneKey, item: JSONObject): Boolean {
        bytes += item.toString().encodeToByteArray().size + 1
        if (items.length() >= limit || bytes > 63_000) {
            response.put("cursor", checkNotNull(last).toString())
            return false
        }
        items.put(item)
        last = key
        return true
    }
}

/** Optional enrichment only with contact access; a contact lookup must never break the page. */
fun Context.phoneName(address: String): String? {
    if (address.isBlank() || checkSelfPermission(android.Manifest.permission.READ_CONTACTS) != 0) return null
    return runCatching {
        val uri = Uri.withAppendedPath(PhoneLookup.CONTENT_FILTER_URI, Uri.encode(address))
        contentResolver.query(uri, arrayOf(PhoneLookup.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0)?.let { name -> FeatureWire.cut(name, 128) } else null
        }
    }.getOrNull()
}
