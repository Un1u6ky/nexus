package nexus.android.notifications

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class NotificationRulesTest {
    @Test
    fun onlyNewsFromOtherApps() {
        assertTrue(NotificationRules.shares("nexus.android", "com.mail", ongoing = false, groupSummary = false, title = "New mail", body = ""))
        assertFalse(NotificationRules.shares("nexus.android", "nexus.android", false, false, "Nexus", "running"))
        assertFalse(NotificationRules.shares("nexus.android", "com.music", ongoing = true, groupSummary = false, title = "Song", body = ""))
        assertFalse(NotificationRules.shares("nexus.android", "com.chat", ongoing = false, groupSummary = true, title = "3 chats", body = ""))
        assertFalse(NotificationRules.shares("nexus.android", "com.chat", false, false, " ", ""))
    }

    @Test
    fun idsAreStableAndShort() {
        val one = NotificationRules.id("0|com.mail|1|null|10001")
        assertEquals(one, NotificationRules.id("0|com.mail|1|null|10001"))
        assertNotEquals(one, NotificationRules.id("0|com.mail|2|null|10001"))
        assertEquals(32, one.length)
    }
}
