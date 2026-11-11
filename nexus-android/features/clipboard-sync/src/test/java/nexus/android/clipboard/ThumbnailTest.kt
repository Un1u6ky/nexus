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

    @Test
    fun onlyAPictureIsAPhoto() {
        val png = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0)
        val pdf = "%PDF-1.7 file".toByteArray()
        org.junit.Assert.assertTrue(isPhoto("image/jpeg", null))
        org.junit.Assert.assertFalse("a copied document is not a photo", isPhoto("application/pdf", png))
        org.junit.Assert.assertTrue("no type: the bytes decide", isPhoto(null, png))
        org.junit.Assert.assertTrue(isPhoto("application/octet-stream", png))
        org.junit.Assert.assertFalse(isPhoto(null, pdf))
        org.junit.Assert.assertFalse(isPhoto(null, null))
    }
}
