package nexus.android.appupdate

import org.json.JSONObject

data class UpdateFile(val name: String, val size: Long, val sha256: String, val url: String)

/** What Check for updates found, as the core read it from the signed latest.json. */
data class UpdateOffer(
    val available: Boolean,
    val version: String,
    val date: String,
    val notes: String,
    val releaseUrl: String,
    val manual: Boolean,
    val file: UpdateFile?,
) {
    companion object {
        fun parse(json: String): UpdateOffer {
            val o = JSONObject(json)
            val f = o.optJSONObject("file")
            return UpdateOffer(
                available = o.getBoolean("available"),
                version = o.getString("version"),
                date = o.optString("date"),
                notes = o.optString("notes"),
                releaseUrl = o.getString("release_url"),
                manual = o.optBoolean("manual"),
                file = f?.let { UpdateFile(it.getString("name"), it.getLong("size"), it.getString("sha256"), it.getString("url")) },
            )
        }
    }
}

/** A failure in words for the window. The message is English and goes through L.t where it is shown. */
class UpdateException(message: String) : Exception(message)
