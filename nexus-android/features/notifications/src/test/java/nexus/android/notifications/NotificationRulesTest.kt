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
    fun aRingingCallGoesToTheComputerAndACallInProgressDoesNot() {
        assertTrue(NotificationRules.incomingCall("call", callType = 1, fullScreen = false))
        assertTrue("an older dialer rings full screen", NotificationRules.incomingCall("call", callType = 0, fullScreen = true))
        assertFalse(NotificationRules.incomingCall("call", callType = 2, fullScreen = false))
        assertFalse(NotificationRules.incomingCall("msg", callType = 0, fullScreen = true))
        assertTrue(NotificationRules.shares("nexus.android", "com.dialer", ongoing = true, groupSummary = false, title = "Anna", body = "Incoming call", incomingCall = true))
        assertFalse(NotificationRules.shares("nexus.android", "com.dialer", ongoing = true, groupSummary = false, title = "Anna", body = "00:12", incomingCall = false))
    }

    @Test
    fun idsAreStableAndShort() {
        val one = NotificationRules.id("0|com.mail|1|null|10001")
        assertEquals(one, NotificationRules.id("0|com.mail|1|null|10001"))
        assertNotEquals(one, NotificationRules.id("0|com.mail|2|null|10001"))
        assertEquals(32, one.length)
    }

    @Test
    fun aTrustedComputerInSightTakesNotificationsEvenBeforeItNamedItsFeatures() {
        assertTrue(NotificationRules.takes(true, true, "macos", listOf("notifications", "clipboard")))
        assertTrue("its features are not known yet", NotificationRules.takes(true, true, "macos", emptyList()))
        assertFalse(NotificationRules.takes(true, true, "linux", listOf("clipboard")))
        assertFalse(NotificationRules.takes(true, true, "ios", listOf("notifications")))
        assertTrue(NotificationRules.takes(true, true, "ios", listOf("notifications", "phone-client")))
        assertFalse(NotificationRules.takes(true, true, "ios", listOf("phone-client")))
        assertFalse(NotificationRules.takes(false, true, "ios", listOf("notifications", "phone-client")))
        assertFalse(NotificationRules.takes(false, true, "macos", listOf("notifications")))
        assertFalse(NotificationRules.takes(true, false, "macos", listOf("notifications")))
    }

    @Test
    fun aNotificationWaitsForAComputerButNotForLong() {
        val backlog = NotificationBacklog(limit = 2, maxAgeSeconds = 120)
        backlog.add(PhoneNotification("old", "Mail", "A", "", 1_000))
        backlog.add(PhoneNotification("code", "Messages", "Bank", "Code 4821", 1_100))
        backlog.add(PhoneNotification("new", "Chat", "B", "", 1_150))
        assertEquals("the oldest one gave way", listOf("code", "new"), backlog.take(1_200).map { it.id })
        assertTrue("taken once", backlog.take(1_200).isEmpty())
        backlog.add(PhoneNotification("stale", "Mail", "C", "", 1_000))
        assertTrue("old news is not sent", backlog.take(1_500).isEmpty())
        backlog.add(PhoneNotification("gone", "Mail", "D", "", 1_000))
        backlog.remove("gone")
        assertTrue(backlog.take(1_001).isEmpty())
    }
}
