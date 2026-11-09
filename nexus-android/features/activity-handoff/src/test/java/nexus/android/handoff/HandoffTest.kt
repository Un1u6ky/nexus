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
}
