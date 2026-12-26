package nexus.android.messages

import android.Manifest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SmsSenderTest {
    @Test
    fun progressReportsSentThenDeliveredForEveryPart() {
        val progress = SmsProgress(2)
        assertNull(progress.record(0, delivery = false, success = true))
        assertEquals("sent", progress.record(1, delivery = false, success = true))
        assertNull(progress.record(0, delivery = false, success = true))
        assertNull(progress.record(0, delivery = true, success = true))
        assertEquals("delivered", progress.record(1, delivery = true, success = true))
        assertNull(progress.record(0, delivery = false, success = false))
        assertEquals("delivered", progress.state)
    }

    @Test
    fun deliveryBeforeSentWaitsAndFailureIsSticky() {
        val one = SmsProgress(1)
        assertNull(one.record(0, delivery = true, success = true))
        assertEquals("delivered", one.record(0, delivery = false, success = true))
        assertEquals("delivered", one.state)

        val failed = SmsProgress(2)
        assertEquals("failed", failed.record(0, delivery = false, success = false))
        assertNull(failed.record(1, delivery = false, success = true))
        assertEquals("failed", failed.state)
        val outOfRange = SmsProgress(1)
        assertNull(outOfRange.record(2, delivery = false, success = false))
        assertNull(outOfRange.state)
    }

    @Test
    fun sendRequestNeedsOneNumberAndText() {
        val good = SmsRequest.parse(JSONObject()
            .put("requestId", "req-1")
            .put("recipients", JSONArray().put("+31 (20) 555-0100"))
            .put("body", "Hello"))
        assertEquals("req-1", good.id)
        assertEquals("+31205550100", good.number)
        assertEquals("Hello", good.body)

        fun rejects(json: JSONObject): Boolean = try {
            SmsRequest.parse(json); false
        } catch (_: IllegalArgumentException) {
            true
        }
        assertTrue(rejects(JSONObject().put("requestId", "r").put("recipients", JSONArray().put("1").put("2")).put("body", "Hi")))
        assertTrue(rejects(JSONObject().put("requestId", "r").put("recipients", JSONArray().put("1")).put("body", "  ")))
        assertTrue(rejects(JSONObject().put("requestId", "r").put("recipients", JSONArray().put("ann@example.com")).put("body", "Hi")))
        assertTrue(rejects(JSONObject().put("requestId", "r").put("recipients", JSONArray().put("1")).put("body", "x".repeat(4097))))
        assertTrue(rejects(JSONObject().put("requestId", " ").put("recipients", JSONArray().put("1")).put("body", "Hi")))
    }

    @Test
    fun smsSharingPermissionsAreReadAndSend() {
        assertEquals(setOf(Manifest.permission.READ_SMS, Manifest.permission.SEND_SMS), SmsSharing.permissions.toSet())
    }
}
