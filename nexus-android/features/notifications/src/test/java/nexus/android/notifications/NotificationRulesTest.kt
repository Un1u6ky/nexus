package nexus.android.notifications

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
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
    @Test
    fun callNotificationStatesComeFromTypeTextAndFlags() {
        assertEquals("ringing", NotificationRules.callState("call", 1, false, true, "Anna", "Incoming call"))
        assertEquals("ringing", NotificationRules.callState("call", 3, false, false, "Anna", "Screening"))
        assertEquals("active", NotificationRules.callState("call", 2, false, true, "Anna", "00:12"))
        assertEquals("ringing", NotificationRules.callState("call", 0, true, true, "Anna", "Ringing"))
        assertEquals("active", NotificationRules.callState("call", 0, false, true, "Anna", "", chronometer = true))
        assertEquals("active", NotificationRules.callState("call", 0, false, true, "Anna", "Ongoing call"))
        assertEquals("ringing", NotificationRules.callState("call", 0, false, false, "Anna", "Входящий звонок"))
        assertEquals("active", NotificationRules.callState("call", 0, false, true, "Anna", "Текущий вызов"))
        assertNull(NotificationRules.callState("msg", 0, true, false, "Anna", "Hi"))
    }

    @Test
    fun callNotificationActionsAreReadFromLabels() {
        assertEquals("answer", NotificationRules.actionKind("Answer"))
        assertEquals("answer", NotificationRules.actionKind("Answer call"))
        assertEquals("answer", NotificationRules.actionKind("Ответить"))
        assertEquals("decline", NotificationRules.actionKind("Decline"))
        assertEquals("decline", NotificationRules.actionKind("Reject"))
        assertEquals("decline", NotificationRules.actionKind("Отклонить"))
        assertEquals("end", NotificationRules.actionKind("Hang up"))
        assertEquals("end", NotificationRules.actionKind("End call"))
        assertEquals("end", NotificationRules.actionKind("Завершить"))
        assertNull(NotificationRules.actionKind("Mute"))
        assertNull(NotificationRules.actionKind(" "))
        assertNull(NotificationRules.actionKind(null))
    }

    @Test
    fun callNotificationControlsFollowAvailabilityAndState() {
        assertEquals(listOf("answer", "decline"), NotificationRules.callActions("ringing", true, true, false))
        assertEquals(listOf("answer", "decline"), NotificationRules.callActions("ringing", true, false, true))
        assertEquals(listOf("decline"), NotificationRules.callActions("ringing", false, true, false))
        assertEquals(emptyList<String>(), NotificationRules.callActions("ringing", false, false, false))
        assertEquals(listOf("end"), NotificationRules.callActions("active", false, false, true))
        assertEquals(listOf("end"), NotificationRules.callActions("active", false, true, false))
        assertEquals(emptyList<String>(), NotificationRules.callActions("ended", true, true, true))
    }

}
