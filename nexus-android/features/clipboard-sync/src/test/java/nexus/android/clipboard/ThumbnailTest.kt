package nexus.android.clipboard

import org.junit.Assert.assertEquals
import org.junit.Test

class ThumbnailTest {
    @Test
    fun sampleKeepsTheShortSideAboveTheSize() {
        assertEquals(1, sampleSize(200, 300, 160))
        assertEquals(4, sampleSize(1600, 1200, 160))
        assertEquals(16, sampleSize(3000, 6000, 160))
    }
}
