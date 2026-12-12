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
            folder.resolve("0.txt").writeText("legacy")
            assertEquals("legacy", ClipboardHistory.load(folder).single().text)
            assertNull(ClipboardHistory.load(folder).single().source)

            ClipboardHistory.save(folder, listOf(text("old"), photo(9), text("stale")))
            val incoming = ClipboardItem(UUID.randomUUID(), "new\nline", null, "iPhone", 1700L)
            ClipboardHistory.save(folder, listOf(incoming, photo(7, 8)))
            val back = ClipboardHistory.load(folder)
            assertEquals(2, back.size)
            assertEquals("new\nline", back[0].text)
            assertNull(back[0].image)
            assertArrayEquals(byteArrayOf(7, 8), back[1].image)
            assertEquals(incoming.source, back[0].source)
            assertEquals(incoming.time, back[0].time)
            assertEquals("one index and two content files", 3, folder.listFiles()!!.size)
            ClipboardHistory.save(folder, back.drop(1))
            assertArrayEquals(byteArrayOf(7, 8), ClipboardHistory.load(folder).single().image)
            ClipboardHistory.save(folder, emptyList())
            assertEquals(emptyList<ClipboardItem>(), ClipboardHistory.load(folder))
            assertEquals(listOf("index.properties"), folder.list()!!.toList())
        } finally {
            folder.deleteRecursively()
        }
    }
}
