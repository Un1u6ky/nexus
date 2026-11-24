package nexus.android.files

import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class TransferHistoryTest {
    private fun record(n: Long, file: String = "photo-$n.jpg") = TransferRecord(UUID(0, n), file, "Phone", "Desk", 1_000 + n, n % 2 == 0L)

    @Test
    fun newestFirstAndAtMostTwentyFive() {
        var list = emptyList<TransferRecord>()
        for (n in 1L..30L) list = TransferHistory.add(list, record(n))
        assertEquals(TransferHistory.LIMIT, list.size)
        assertEquals(UUID(0, 30), list.first().id)
        assertEquals(UUID(0, 6), list.last().id)
    }

    @Test
    fun theSameTransferIsKeptOnce() {
        val list = TransferHistory.add(TransferHistory.add(emptyList(), record(1)), record(1))
        assertEquals(1, list.size)
    }

    @Test
    fun linesComeBackAsTheyWent() {
        val list = listOf(record(1, "a\tb\nc.txt"), record(2))
        val back = TransferHistory.decode(TransferHistory.encode(list))
        assertEquals(2, back.size)
        assertEquals("a b c.txt", back[0].file)
        assertEquals(list[1], back[1])
    }

    @Test
    fun aBrokenLineIsSkipped() {
        val text = "nonsense\n" + TransferHistory.encode(listOf(record(4)))
        val back = TransferHistory.decode(text)
        assertEquals(listOf(record(4)), back)
        assertTrue(TransferHistory.decode(null).isEmpty())
    }

    @Test
    fun theOtherDeviceIsWhereAFileCameFromOrWent() {
        assertEquals("Desk", TransferRecord(UUID(0, 1), "a", "Phone", "Desk", 0, incoming = false).peer)
        assertEquals("Desk", TransferRecord(UUID(0, 1), "a", "Desk", "Phone", 0, incoming = true).peer)
    }

    @Test
    fun aFileKindComesFromItsExtension() {
        assertEquals(FileKind.PDF, FileKinds.of("Презентация.PDF"))
        assertEquals(FileKind.IMAGE, FileKinds.of("Фото_отпуск.jpg"))
        assertEquals(FileKind.ARCHIVE, FileKinds.of("Архив проекта.zip"))
        assertEquals(FileKind.VIDEO, FileKinds.of("clip.mov"))
        assertEquals(FileKind.APP, FileKinds.of("Nexus-1.0.ipa"))
        assertEquals(FileKind.CODE, FileKinds.of("ui.xml"))
        assertEquals(FileKind.OTHER, FileKinds.of("Makefile"))
    }
}
