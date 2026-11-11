package nexus.android.handoff

import nexus.android.core.Handoff
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class HandoffTest {
    @Test
    fun incomingLinkAndText() {
        assertEquals(HandoffIncoming.Arrival.Link("https://a.b"), HandoffIncoming.decode("""{"feature":"handoff","kind":"open","url":"https://a.b"}"""))
        assertEquals(HandoffIncoming.Arrival.Text("hi"), HandoffIncoming.decode("""{"feature":"handoff","kind":"open","text":"hi"}"""))
        assertNull(HandoffIncoming.decode("""{"feature":"handoff","kind":"open"}"""))
    }

    @Test
    fun outgoingMessageRoundTrips() {
        val json = Handoff.message("https://nexus.dev/x")!!
        assertEquals(HandoffIncoming.Arrival.Link("https://nexus.dev/x"), HandoffIncoming.decode(json))
    }

    @Test
    fun historyKeepsFiveAndComesBack() {
        var history = emptyList<HandoffRecord>()
        repeat(7) { history = HandoffHistory.add(history, HandoffRecord("Mac", incoming = it % 2 == 0, shown = "https://a.b/$it", time = 1000L + it)) }
        assertEquals(5, history.size)
        assertEquals("https://a.b/6", history.first().shown)
        assertEquals("https://a.b/2", history.last().shown)
        val back = HandoffHistory.decode(HandoffHistory.encode(history))
        assertEquals(history.map { listOf(it.peer, it.incoming, it.shown, it.time) }, back.map { listOf(it.peer, it.incoming, it.shown, it.time) })
        assertEquals(emptyList<HandoffRecord>(), HandoffHistory.decode("not a list"))
    }
}
