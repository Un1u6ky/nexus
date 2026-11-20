package nexus.android.core

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FeatureWireTest {
    @Test
    fun handoffTellsLinksFromText() {
        assertEquals("https://example.com/a", Handoff.link("https://example.com/a"))
        assertEquals("https://example.com", Handoff.link("example.com"))
        assertEquals("mailto:a@b.c", Handoff.link("mailto:a@b.c"))
        assertNull(Handoff.link("ftp://example.com"))
        assertNull(Handoff.link("hello there"))
        assertNull(Handoff.link("javascript:alert(1)"))
        val text = JSONObject(Handoff.message("just some words")!!)
        assertEquals("handoff", text.getString("feature"))
        assertEquals("just some words", text.getString("text"))
        assertTrue(!text.has("url"))
        assertEquals("https://nexus.dev", JSONObject(Handoff.message("  nexus.dev ")!!).getString("url"))
        assertNull(Handoff.message("   "))
    }

    @Test
    fun cutCountsBytesAndKeepsWholeLetters() {
        val russian = "Привет".repeat(100)
        val cut = FeatureWire.cut(russian, 256)
        assertTrue(cut.encodeToByteArray().size <= 256)
        assertEquals(128, cut.length)
        assertEquals("abc", FeatureWire.cut("abc", 3))
        assertEquals("a", FeatureWire.cut("a😀", 4))
    }

    @Test
    fun notificationGetsATitle() {
        val post = JSONObject(NotificationWire.post("1", "Mail", "", "Hi", 5))
        assertEquals("Mail", post.getString("title"))
        assertEquals(5, post.getLong("time"))
        assertEquals("dismiss", JSONObject(NotificationWire.dismiss("1")).getString("kind"))
    }

    @Test
    fun aNotificationSaysWhenItTakesAReply() {
        assertTrue(JSONObject(NotificationWire.post("1", "Chat", "Anna", "Hi", 5, reply = true)).getBoolean("reply"))
        assertTrue(!JSONObject(NotificationWire.post("1", "Mail", "Bob", "Hi", 5)).has("reply"))
        assertEquals("n1" to "On my way", NotificationWire.reply("""{"feature":"notifications","kind":"reply","id":"n1","text":"On my way"}"""))
        assertNull(NotificationWire.reply("""{"feature":"notifications","kind":"reply","id":"n1","text":"  "}"""))
        assertNull(NotificationWire.reply("""{"feature":"notifications","kind":"dismiss","id":"n1"}"""))
    }

    @Test
    fun callNumbersAreCleaned() {
        assertEquals("+1 (555) 123-4567", Calls.clean("tel:+1 (555) 123-4567"))
        assertEquals("+15551234", Calls.clean("tel:%2B15551234?call"))
        assertNull(Calls.clean("no digits"))
        assertEquals(CallDial("123", "Ann"), Calls.decode("""{"feature":"calls","kind":"dial","number":"123","name":"Ann"}"""))
    }

    @Test
    fun messagesAndControl() {
        val compose = Messages.decode("""{"feature":"messages","kind":"compose","recipients":["+1","+2"],"body":"Hi"}""")!!
        assertEquals("smsto:+1,+2", Messages.address(compose))
        val command = JSONObject(Control.command(FeatureName.DEVICE_CONTROL, "set-volume", 1.5))
        assertEquals(1.0, command.getDouble("value"), 0.0)
        val state = ControlState.decode("""{"feature":"device-control","kind":"state","volume":0.4,"muted":false,"actions":["lock"]}""")!!
        assertEquals(0.4, state.volume!!, 0.0)
        assertEquals(listOf("lock"), state.actions)
    }

    @Test
    fun presenceRoundTrips() {
        val state = PresenceState(PresenceKind.Locked, 10)
        assertEquals(state, PresenceState.decode(state.encode()))
        assertNull(PresenceState.decode("""{"state":"asleep"}"""))
    }

    @Test
    fun requestsAreKeptInRange() {
        val list = ListRequest.decode("""{"requestId":"r","offset":-4,"limit":900}""")!!
        assertEquals(0, list.offset)
        assertEquals(200, list.limit)
        val calendar = CalendarRequest.decode("""{"requestId":"r","from":0,"to":99999999}""")!!
        assertEquals(62L * 86_400, calendar.to)
        assertEquals(listOf("a", "b"), IdsRequest.decode("""{"requestId":"r","ids":["a","b"]}""")!!.ids)
    }

    @Test
    fun pagesStayUnderTheFrameBudget() {
        val items = (0 until 500).map { JSONObject().put("id", "$it").put("name", "x".repeat(300)) }
        val pages = FeaturePaging.pages(items)
        assertTrue(pages.size > 1)
        assertEquals(500, pages.sumOf { it.size })
        pages.forEach { page -> assertTrue(FeaturePaging.array(page).toString().length <= FeaturePaging.FRAME_BUDGET + 1000) }
        assertEquals(1, FeaturePaging.pages(emptyList()).size)
    }

    @Test
    fun errorsAndEnvelopes() {
        val json = FeatureWire.error(FeatureName.PHOTOS, "r1", "denied")
        val envelope = FeatureWire.envelope(json)!!
        assertEquals("photos", envelope.feature)
        assertEquals("error", envelope.kind)
        assertEquals("r1", envelope.requestId)
        assertNull(FeatureWire.envelope("not json"))
        assertEquals(12, FeatureWire.requestId().length)
    }
}
