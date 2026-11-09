package nexus.android.calendar

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

class CalendarRulesTest {
    @Test
    fun colourDropsAlpha() {
        assertEquals("#1B6B4A", CalendarRules.hex(0xFF1B6B4A.toInt()))
        assertNull(CalendarRules.hex(null))
    }

    @Test
    fun eventEndsAfterItStarts() {
        val event = CalendarRules.event("1-2", "Standup", 10_000, 5_000, false, "", null, null)
        assertEquals(10, event.getLong("start"))
        assertEquals(10, event.getLong("end"))
        assertFalse(event.has("location"))
        assertFalse(event.has("color"))
    }
}
