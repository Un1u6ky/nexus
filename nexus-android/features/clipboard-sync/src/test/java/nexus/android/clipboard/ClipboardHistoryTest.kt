package nexus.android.clipboard

import java.nio.file.Files
import java.util.UUID
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ClipboardHistoryTest {
    private fun text(value: String) = ClipboardItem(UUID.randomUUID(), value, null)
    private fun photo(vararg bytes: Byte) = ClipboardItem(UUID.randomUUID(), null, bytes)

    @Test
    fun keepsTenNewestFirstAndSkipsARepeat() {
        var history = emptyList<ClipboardItem>()
        history = ClipboardHistory.add(history, text("one"))
        history = ClipboardHistory.add(history, text("one"))
        assertEquals("a repeat of the newest copy is skipped", 1, history.size)
        history = ClipboardHistory.add(history, photo(1, 2, 3))
        history = ClipboardHistory.add(history, photo(1, 2, 3))
        assertEquals(2, history.size)
        repeat(12) { history = ClipboardHistory.add(history, text("text $it")) }
        assertEquals(10, history.size)
        assertEquals("text 11", history.first().text)
        assertEquals("text 2", history.last().text)
    }

    @Test
    fun comesBackAfterNexusCloses() {
        val folder = Files.createTempDirectory("clip").toFile()
        try {
            ClipboardHistory.save(folder, listOf(text("old"), photo(9), text("stale")))
            ClipboardHistory.save(folder, listOf(text("new\nline"), photo(7, 8)))
            val back = ClipboardHistory.load(folder)
            assertEquals(2, back.size)
            assertEquals("new\nline", back[0].text)
            assertNull(back[0].image)
            assertArrayEquals(byteArrayOf(7, 8), back[1].image)
            assertEquals("nothing of the longer list is left behind", 2, folder.listFiles()!!.size)
        } finally {
            folder.deleteRecursively()
        }
    }
}
