package nexus.android.calendar

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.provider.CalendarContract
import java.util.UUID
import java.util.concurrent.Executors
import nexus.android.core.CalendarRequest
import nexus.android.core.FeatureName
import nexus.android.core.FeaturePaging
import nexus.android.core.FeatureWire
import org.json.JSONObject

object CalendarRules {
    /** The calendar colour as #RRGGBB, without the alpha Android keeps in the top byte. */
    fun hex(color: Int?): String? = color?.let { String.format("#%06X", it and 0xFFFFFF) }

    fun event(id: String, title: String, startMs: Long, endMs: Long, allDay: Boolean, location: String?, calendar: String?, color: Int?): JSONObject {
        val start = (startMs / 1000).coerceAtLeast(0)
        return JSONObject()
            .put("id", FeatureWire.id(id))
            .put("title", FeatureWire.cut(title, 512))
            .put("start", start)
            .put("end", (endMs / 1000).coerceAtLeast(start))
            .put("allDay", allDay)
            .apply {
                if (!location.isNullOrBlank()) put("location", FeatureWire.cut(location, 256))
                if (!calendar.isNullOrBlank()) put("calendar", FeatureWire.cut(calendar, 128))
                hex(color)?.let { put("color", it) }
            }
    }
}

/**
 * Answers a trusted computer that reads this phone's calendar, when Calendar is turned on under
 * Settings › Share from this phone and Android allowed reading it.
 */
class CalendarSharing(private val context: Context) {
    var reply: ((String, UUID) -> Unit)? = null
    private val work = Executors.newSingleThreadExecutor()

    companion object {
        const val PERMISSION = Manifest.permission.READ_CALENDAR

        fun allowed(context: Context): Boolean = context.checkSelfPermission(PERMISSION) == PackageManager.PERMISSION_GRANTED
    }

    fun handle(json: String, from: UUID, enabled: Boolean) {
        val request = CalendarRequest.decode(json) ?: return
        if (!enabled) return fail("disabled", request.requestId, from)
        if (!allowed(context)) return fail("denied", request.requestId, from)
        work.execute { runCatching { send(request, from) } }
    }

    private fun fail(reason: String, requestId: String, peer: UUID) {
        reply?.invoke(FeatureWire.error(FeatureName.CALENDAR, requestId, reason), peer)
    }

    private fun send(request: CalendarRequest, peer: UUID) {
        val uri = CalendarContract.Instances.CONTENT_URI.buildUpon().also {
            ContentUris.appendId(it, request.from * 1000)
            ContentUris.appendId(it, request.to * 1000)
        }.build()
        val events = mutableListOf<JSONObject>()
        context.contentResolver.query(
            uri,
            arrayOf(
                CalendarContract.Instances.EVENT_ID,
                CalendarContract.Instances.BEGIN,
                CalendarContract.Instances.TITLE,
                CalendarContract.Instances.END,
                CalendarContract.Instances.ALL_DAY,
                CalendarContract.Instances.EVENT_LOCATION,
                CalendarContract.Instances.CALENDAR_DISPLAY_NAME,
                CalendarContract.Instances.DISPLAY_COLOR,
            ),
            null,
            null,
            "${CalendarContract.Instances.BEGIN} ASC",
        )?.use { cursor ->
            while (cursor.moveToNext() && events.size < 500) {
                events += CalendarRules.event(
                    id = "${cursor.getLong(0)}-${cursor.getLong(1)}",
                    title = cursor.getString(2).orEmpty(),
                    startMs = cursor.getLong(1),
                    endMs = cursor.getLong(3),
                    allDay = cursor.getInt(4) != 0,
                    location = cursor.getString(5),
                    calendar = cursor.getString(6),
                    color = if (cursor.isNull(7)) null else cursor.getInt(7),
                )
            }
        }
        // One frame holds 64 KiB, so a busy range goes in several replies with the same request id.
        for (page in FeaturePaging.pages(events, limit = 500)) {
            val body = FeatureWire.body(FeatureName.CALENDAR, "items")
                .put("requestId", request.requestId)
                .put("items", FeaturePaging.array(page))
                .put("total", events.size)
            reply?.invoke(body.toString(), peer)
        }
    }
}
