package nexus.android.photos

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PhotoRulesTest {
    @Test
    fun itemsTellPhotosFromVideos() {
        val photo = PhotoRules.item(5, 100, "image/jpeg", 4000, 3000, 0)
        assertEquals("5", photo.getString("id"))
        assertEquals("photo", photo.getString("kind"))
        assertFalse(photo.has("duration"))
        val video = PhotoRules.item(6, 100, "video/mp4", 1920, 1080, 2500)
        assertEquals("video", video.getString("kind"))
        assertEquals(2.5, video.getDouble("duration"), 0.0)
    }

    @Test
    fun thumbnailsShrinkUntilTheyFit() {
        val tried = mutableListOf<Pair<Float, Int>>()
        val bytes = PhotoRules.fit { scale, quality ->
            tried += scale to quality
            ByteArray(if (scale < 0.6f) 30_000 else 90_000)
        }
        assertTrue(bytes!!.size <= PhotoRules.MAX_THUMB)
        assertEquals(70, tried.first().second)
        assertNull(PhotoRules.fit { _, _ -> ByteArray(100_000) })
    }
}
