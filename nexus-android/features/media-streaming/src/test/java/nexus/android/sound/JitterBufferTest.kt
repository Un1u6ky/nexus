package nexus.android.sound

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class JitterBufferTest {
    // 48 kHz stereo PCM16: 192 bytes a millisecond, 20 ms blocks.
    private fun block() = ByteArray(192 * 20)

    @Test
    fun waitsBeforeItStarts() {
        val buffer = JitterBuffer(192.0)
        repeat(5) { buffer.add(block()) }
        assertNull(buffer.take())
        buffer.add(block())
        assertNotNull(buffer.take())
        assertTrue(buffer.started)
    }

    @Test
    fun dropsOldSoundWhenItPilesUp() {
        val buffer = JitterBuffer(192.0)
        repeat(40) { buffer.add(block()) }
        assertTrue(buffer.queuedMs <= 450.0)
    }

    @Test
    fun runsDryAndFillsAgain() {
        val buffer = JitterBuffer(192.0)
        repeat(6) { buffer.add(block()) }
        repeat(6) { assertNotNull(buffer.take()) }
        assertNull(buffer.take())
        buffer.add(block())
        assertNull(buffer.take())
        assertEquals(20.0, buffer.queuedMs, 0.01)
    }
}
