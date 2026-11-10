package nexus.android.files

import java.util.TimeZone
import org.junit.Assert.assertEquals
import org.junit.Test

class LogBookTest {
    @Test
    fun aLineStartsWithItsTimeAndTag() {
        val time = LogBook.clock(45_296_000L, TimeZone.getTimeZone("UTC"))
        assertEquals("12:34:56", time)
        assertEquals("12:34:56 [TRANSFER] ", LogLine(time, LogTag.TRANSFER, "Transfer completed").head)
    }

    @Test
    fun linesStayOldestFirstAndTheBookKeepsTheLastFourHundred() {
        var lines = emptyList<LogLine>()
        repeat(450) { lines = LogBook.add(lines, LogLine("00:00:00", LogTag.DISCOVERY, "line $it")) }
        assertEquals(LogBook.LIMIT, lines.size)
        assertEquals("line 50", lines.first().text)
        assertEquals("line 449", lines.last().text)
    }

    @Test
    fun theSameLineTwiceInARowIsKeptOnceWithTheLaterTime() {
        val first = LogBook.add(emptyList(), LogLine("10:00:00", LogTag.ERROR, "No route"))
        val second = LogBook.add(first, LogLine("10:00:05", LogTag.ERROR, "No route"))
        assertEquals(listOf(LogLine("10:00:05", LogTag.ERROR, "No route")), second)
        assertEquals(2, LogBook.add(second, LogLine("10:00:06", LogTag.BLUETOOTH, "No route")).size)
    }
}
