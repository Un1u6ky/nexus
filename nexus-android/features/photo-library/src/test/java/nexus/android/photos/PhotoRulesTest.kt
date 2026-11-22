package nexus.android.photos

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PhotoRulesTest {
    @Test
    fun sameNamesGetACopyName() {
        val taken = HashSet<String>()
        fun next(name: String?, id: String) = PhotoRules.fileName(name, id, taken).also { taken += it }
        assertEquals("image.jpg", next("image.jpg", "1"))
        assertEquals("image-copy.jpg", next("image.jpg", "2"))
        assertEquals("image-copy-2.jpg", next("image.jpg", "3"))
        assertEquals("README-copy", next("README", "4").let { next("README", "5") })
        assertEquals("a_b.png", next("a/b.png", "6"))
        assertEquals("photo-7", next("..", "7"))
        assertEquals("photo-8", next(null, "8"))
    }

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
