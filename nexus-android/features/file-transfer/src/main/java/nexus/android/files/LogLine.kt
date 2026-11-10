package nexus.android.files

import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/** What a line of the connection log is about. The names are shown as they are, as on the iPhone. */
enum class LogTag { DISCOVERY, PAIRING, TRANSFER, BLUETOOTH, FEATURE, ERROR }

/** One line of the connection log. The text stays English and is translated where it is drawn. */
data class LogLine(val time: String, val tag: LogTag, val text: String) {
    /** "12:51:07 [TRANSFER] " goes before the text. */
    val head: String get() = "$time [$tag] "
}

object LogBook {
    const val LIMIT = 400

    /** The time of day a line was written, as on the iPhone. */
    fun clock(millis: Long, zone: TimeZone = TimeZone.getDefault()): String {
        val format = SimpleDateFormat("HH:mm:ss", Locale.US)
        format.timeZone = zone
        return format.format(Date(millis))
    }

    /** Oldest first. The same line twice in a row is kept once, with the later time. */
    fun add(lines: List<LogLine>, line: LogLine): List<LogLine> {
        val last = lines.lastOrNull()
        val kept = if (last != null && last.tag == line.tag && last.text == line.text) lines.dropLast(1) else lines
        return (kept + line).takeLast(LIMIT)
    }
}
