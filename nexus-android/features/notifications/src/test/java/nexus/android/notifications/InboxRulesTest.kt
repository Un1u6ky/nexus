package nexus.android.notifications

import nexus.android.core.MessageCompose
import org.junit.Assert.assertEquals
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
        val two = InboxItem("PC", InboxKind.Link("https://a.b"))
        val items = InboxRules.done(listOf(one, two), one.id)
        assertEquals(1, InboxRules.waiting(items))
        assertTrue(items.first().done)
    }

    @Test
    fun titles() {
        assertEquals("Ann · +1", InboxRules.title(InboxKind.Call("+1", "Ann")))
        assertEquals("+1, +2", InboxRules.title(InboxKind.Message(MessageCompose(listOf("+1", "+2"), "Hi"))))
        assertEquals("Hi", InboxRules.title(InboxKind.Message(MessageCompose(emptyList(), "Hi"))))
    }
}
