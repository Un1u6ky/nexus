package nexus.android.presence

import java.util.UUID
import nexus.android.core.PresenceKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PresenceTest {
    @Test
    fun phoneState() {
        assertEquals(PresenceKind.Active, PhonePresence.state(onScreen = true, interactive = true, locked = false))
        assertEquals(PresenceKind.Background, PhonePresence.state(onScreen = false, interactive = true, locked = false))
        assertEquals(PresenceKind.Locked, PhonePresence.state(onScreen = true, interactive = false, locked = false))
        assertEquals(PresenceKind.Locked, PhonePresence.state(onScreen = false, interactive = true, locked = true))
    }

    @Test
    fun bookKeepsTheLastState() {
        val book = PresenceBook()
        val id = UUID.randomUUID()
        assertNull(book.state(id))
        assertTrue(book.receive("""{"feature":"presence","kind":"state","state":"idle","since":1}""", id))
        assertFalse(book.receive("""{"state":"nope"}""", id))
        assertEquals(PresenceKind.Idle, book.state(id))
    }
}
