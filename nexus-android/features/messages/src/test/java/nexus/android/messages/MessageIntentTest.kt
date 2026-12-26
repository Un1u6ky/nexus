package nexus.android.messages

import nexus.android.core.MessageCompose
import nexus.android.core.Messages
import org.junit.Assert.assertEquals
import org.junit.Test

class MessageIntentTest {
    @Test
    fun addressAndSummary() {
        val message = MessageCompose(listOf("+1 555", "+2"), "Running late\nsee you")
        assertEquals("smsto:+1 555,+2", Messages.address(message))
        assertEquals("+1 555, +2 · Running late", MessageIntent.summary(message))
        assertEquals("Hi", MessageIntent.summary(MessageCompose(emptyList(), "Hi")))
        assertEquals("+1 555", MessageIntent.summary(MessageCompose(listOf("+1 555"), "")))
    }
}
