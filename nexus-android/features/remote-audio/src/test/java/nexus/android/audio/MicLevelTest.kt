package nexus.android.audio

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class MicLevelTest {
    private fun block(value: Short, count: Int = 960): ByteArray {
        val bytes = ByteArray(count * 2)
        for (index in 0 until count) {
            bytes[index * 2] = (value.toInt() and 0xFF).toByte()
            bytes[index * 2 + 1] = (value.toInt() shr 8).toByte()
        }
        return bytes
    }

    @Test
    fun silenceIsZero() {
        assertEquals(0f, MicLevel.of(block(0)), 0f)
        assertEquals(0f, MicLevel.of(ByteArray(0)), 0f)
    }

    @Test
    fun fullScaleIsOne() {
        assertEquals(1f, MicLevel.of(block(Short.MAX_VALUE)), 0.001f)
        assertEquals(1f, MicLevel.of(block(Short.MIN_VALUE)), 0.001f)
    }

    @Test
    fun louderIsHigher() {
        val quiet = MicLevel.of(block(300))
        val loud = MicLevel.of(block(9000))
        assertTrue(quiet > 0f)
        assertTrue(loud > quiet)
    }
}
