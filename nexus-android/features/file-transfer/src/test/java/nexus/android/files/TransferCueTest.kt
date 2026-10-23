package nexus.android.files

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class TransferCueTest {
    @Test
    fun chimeMatchesTheOtherApps() {
        val knock = TransferCue.samples(TransferCue.Kind.Sending)
        val finished = TransferCue.samples(TransferCue.Kind.Sent)
        assertTrue("a single chime is one knock", knock.size == (0.24 * 48_000).toInt())
        assertTrue("a finished transfer knocks twice", finished.size > knock.size)
        assertTrue("the knock stays inside the speaker range", abs(knock[400]) > 0 && knock.all { abs(it) <= 1.2f })
        val now = 1_000L
        assertTrue("the first chime plays", TransferCue.accepts(null, now))
        assertFalse("a repeat inside a third of a second is dropped", TransferCue.accepts(now, now + 200))
        assertTrue("a later chime plays", TransferCue.accepts(now, now + 350))
    }

    @Test
    fun transferBarFollowsTheBytes() {
        assertEquals(0f, transferFraction(0, 0, "Transferring"))
        assertEquals(0.5f, transferFraction(50, 100, "Transferring"))
        assertEquals(1f, transferFraction(40, 100, "Completed"))
    }
}
