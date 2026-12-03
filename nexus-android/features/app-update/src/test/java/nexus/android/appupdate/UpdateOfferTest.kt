package nexus.android.appupdate

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

class UpdateOfferTest {
    @Test
    fun offerWithFileIsRead() {
        val offer = UpdateOffer.parse(
            """{"available":true,"version":"1.1","date":"2026-12-10","notes":"Fixes.","release_url":"https://github.com/Un1u6ky/nexus/releases/tag/v1.1","manual":false,"file":{"name":"Nexus-1.1.apk","size":42,"sha256":"${"a".repeat(64)}","url":"https://github.com/Un1u6ky/nexus/releases/download/v1.1/Nexus-1.1.apk"}}""",
        )
        assertTrue(offer.available)
        assertFalse(offer.manual)
        assertEquals("Nexus-1.1.apk", offer.file?.name)
        assertEquals(42L, offer.file?.size)
    }

    @Test
    fun latestVersionHasNoFile() {
        val offer = UpdateOffer.parse("""{"available":false,"version":"1.0","date":"","notes":"","release_url":"https://x","manual":false,"file":null}""")
        assertFalse(offer.available)
        assertNull(offer.file)
    }

    @Test
    fun apkGoesIntoItsOwnCacheFolderAndIsCleared() {
        val cache = Files.createTempDirectory("nexus-update").toFile()
        val target = AppUpdater.downloadFile(cache, UpdateFile("Nexus-1.1.apk", 3, "0".repeat(64), "https://x"))
        assertEquals(File(File(cache, "update"), "Nexus-1.1.apk"), target)
        target.parentFile!!.mkdirs()
        target.writeText("apk")
        File(cache, "keep.txt").writeText("other")
        AppUpdater.clear(cache)
        assertFalse(target.exists())
        assertTrue(File(cache, "keep.txt").exists())
        cache.deleteRecursively()
    }
}
