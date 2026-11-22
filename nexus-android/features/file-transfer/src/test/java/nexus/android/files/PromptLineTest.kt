package nexus.android.files

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PromptLineTest {
    private data class Offer(val id: Int, val name: String)

    @Test
    fun secondOfferWaitsForTheFirst() {
        val line = PromptLine<Int, Offer> { it.id }
        line.add(Offer(1, "a.txt"))
        line.add(Offer(2, "b.txt"))
        assertEquals(1, line.shown?.id)
        assertEquals(1, line.waitingCount)
        line.drop(1)
        assertEquals("the next offer shows once the first is answered", 2, line.shown?.id)
        line.drop(2)
        assertNull(line.shown)
    }

    @Test
    fun withdrawnOfferLeavesTheLine() {
        val line = PromptLine<Int, Offer> { it.id }
        line.add(Offer(1, "a.txt"))
        line.add(Offer(2, "b.txt"))
        line.drop(2)
        assertFalse(line.holds(2))
        assertEquals(1, line.shown?.id)
        line.drop(1)
        assertNull("a withdrawn offer never shows", line.shown)
    }

    @Test
    fun repeatKeepsItsPlace() {
        val line = PromptLine<Int, Offer> { it.id }
        line.add(Offer(1, "a.txt"))
        line.add(Offer(2, "b.txt"))
        line.add(Offer(1, "a2.txt"))
        line.add(Offer(2, "b2.txt"))
        assertEquals("a2.txt", line.shown?.name)
        assertEquals(1, line.waitingCount)
        line.drop(1)
        assertEquals("b2.txt", line.shown?.name)
    }

    @Test
    fun onlyContentUrisAreSent() {
        assertTrue(SharedFiles.accepts("content"))
        assertFalse(SharedFiles.accepts("file"))
        assertFalse(SharedFiles.accepts(null))
        assertFalse(SharedFiles.accepts("android.resource"))
    }
}
