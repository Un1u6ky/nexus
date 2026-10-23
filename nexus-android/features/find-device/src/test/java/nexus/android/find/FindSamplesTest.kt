package nexus.android.find

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class FindSamplesTest {
    @Test
    fun theFindSoundLastsTwentySeconds() {
        assertEquals("the find sound lasts 20 seconds", 48_000 * 20, FindSamples.count)
        assertTrue(abs(FindSamples.frame(48_000 / 100)) > 0f)
        assertEquals("the gaps between chirps are silent", 0f, FindSamples.frame(48_000 * 4 / 10))
    }
}
