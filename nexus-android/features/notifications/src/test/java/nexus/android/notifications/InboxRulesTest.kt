package nexus.android.notifications

import java.util.UUID
import nexus.android.core.MessageCompose
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class InboxRulesTest {
    @Test
    fun newestFirstAndLimited() {
        var items = emptyList<InboxItem>()
        repeat(120) { items = InboxRules.add(items, InboxItem("Mac", InboxKind.Text("$it"))) }
        assertEquals(InboxRules.LIMIT, items.size)
        assertEquals("119", (items.first().kind as InboxKind.Text).text)
    }

    @Test
    fun doneLeavesTheWaitingCount() {
        val one = InboxItem("Mac", InboxKind.Call("+1", "Ann"))
        val two = InboxItem("PC", InboxKind.Call("+1 555 0100", null))
        val items = InboxRules.done(listOf(one, two), one.id)
        assertEquals(1, InboxRules.waiting(items))
        assertTrue(items.first().done)
    }

    @Test
    fun historyIsPerDeviceAndOpeningItClearsOnlyThatCount() {
        val mac = UUID.randomUUID()
        val pc = UUID.randomUUID()
        var items = InboxRules.add(emptyList(), InboxItem("Mac", InboxKind.Text("a"), peerId = mac))
        items = InboxRules.add(items, InboxItem("PC", InboxKind.Call("+1 555 0100", null), peerId = pc))
        assertEquals(listOf(pc), InboxRules.from(items, pc).map { it.peerId })
        assertEquals(2, InboxRules.unread(items))
        assertEquals(1, InboxRules.unread(items, mac))
        val seen = InboxRules.seen(items, mac)
        assertEquals(0, InboxRules.unread(seen, mac))
        assertEquals(1, InboxRules.unread(seen))
        assertSame(seen, InboxRules.seen(seen, mac))
        assertEquals(mac, InboxRules.clear(seen, pc).single().peerId)
    }

    @Test
    fun openingTheBellMarksEverythingSeen() {
        val mac = UUID.randomUUID()
        var items = InboxRules.add(emptyList(), InboxItem("Mac", InboxKind.Text("a"), peerId = mac))
        items = InboxRules.add(items, InboxItem("PC", InboxKind.Text("b"), peerId = UUID.randomUUID()))
        val seen = InboxRules.seenAll(items)
        assertEquals(0, InboxRules.unread(seen))
        assertSame(seen, InboxRules.seenAll(seen))
    }

    @Test
    fun titles() {
        assertEquals("Ann · +1", InboxRules.title(InboxKind.Call("+1", "Ann")))
        assertEquals("+1, +2", InboxRules.title(InboxKind.Message(MessageCompose(listOf("+1", "+2"), "Hi"))))
        assertEquals("Hi", InboxRules.title(InboxKind.Message(MessageCompose(emptyList(), "Hi"))))
    }
}
