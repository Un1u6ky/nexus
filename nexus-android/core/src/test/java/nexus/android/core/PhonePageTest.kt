package nexus.android.core

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PhonePageTest {
    @Test
    fun capabilitiesAreAdvertised() {
        assertTrue(FeatureName.CALLS_REMOTE in FeatureName.all)
        assertTrue(FeatureName.MESSAGES_SYNC in FeatureName.all)
        assertEquals("calls-remote", FeatureName.CALLS_REMOTE)
        assertEquals("messages-sync", FeatureName.MESSAGES_SYNC)
    }

    @Test
    fun phoneKeysRoundTripAndOrder() {
        val key = PhoneKey(1_700_000_000_000L, 42)
        assertEquals(key, PhoneKey.parse(key.toString()))
        assertTrue(key.olderThan(PhoneKey(1_700_000_000_001L, 1)))
        assertTrue(key.olderThan(PhoneKey(1_700_000_000_000L, 43)))
        assertFalse(key.olderThan(PhoneKey(1_700_000_000_000L, 42)))
    }

    @Test
    fun pageKeepsCursorOfLastIncludedItem() {
        val request = JSONObject().put("requestId", "r1").put("limit", 2)
        val page = PhonePage(request, FeatureName.CALLS, "history")
        assertTrue(page.add(PhoneKey(10, 2), JSONObject().put("id", "a")))
        assertTrue(page.add(PhoneKey(10, 1), JSONObject().put("id", "b")))
        assertFalse(page.add(PhoneKey(9, 9), JSONObject().put("id", "c")))
        val response = page.response
        assertEquals("calls", response.getString("feature"))
        assertEquals("history", response.getString("kind"))
        assertEquals("r1", response.getString("requestId"))
        assertEquals(2, response.getJSONArray("items").length())
        assertEquals("10:1", response.getString("cursor"))
    }

    @Test
    fun pageReadsCursorOrBeforeAndRejectsBadLimits() {
        val cursor = PhonePage(JSONObject().put("requestId", "r").put("limit", 5).put("cursor", "7:3"),
            FeatureName.MESSAGES, "threads")
        assertEquals(PhoneKey(7, 3), cursor.before)
        val before = PhonePage(JSONObject().put("requestId", "r").put("limit", 5).put("before", "8:1"),
            FeatureName.MESSAGES, "thread")
        assertEquals(PhoneKey(8, 1), before.before)
        var refused = false
        try {
            PhonePage(JSONObject().put("requestId", "r").put("limit", 201), FeatureName.CALLS, "history")
        } catch (_: IllegalArgumentException) {
            refused = true
        }
        assertTrue(refused)
    }

    @Test
    fun pageStopsAtFrameBudget() {
        val request = JSONObject().put("requestId", "r").put("limit", 200)
        val page = PhonePage(request, FeatureName.MESSAGES, "threads")
        var added = 0
        val big = JSONObject().put("body", "x".repeat(4096))
        while (page.add(PhoneKey((100 - added).toLong(), added.toLong()), big)) added++
        assertTrue(added > 0 && added < 200)
        assertTrue(page.response.toString().length <= 66_000)
        assertEquals("${100 - added + 1}:${added - 1}", page.response.getString("cursor"))
    }
}
