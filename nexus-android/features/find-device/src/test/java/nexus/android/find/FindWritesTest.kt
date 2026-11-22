package nexus.android.find

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FindWritesTest {
    private val packet = ByteArray(155) { it.toByte() }

    @Test
    fun piecesMakeOnePacket() {
        val writes = FindWrites()
        assertTrue(writes.write("a", 0, packet.copyOfRange(0, 100), prepared = false) is FindWrites.Outcome.Waiting)
        val done = writes.write("a", 100, packet.copyOfRange(100, 155), prepared = false)
        assertArrayEquals(packet, (done as FindWrites.Outcome.Packet).bytes)
        assertEquals(0, writes.waiting())
    }

    @Test
    fun longWriteWaitsForExecute() {
        val writes = FindWrites()
        writes.write("a", 0, packet.copyOfRange(0, 80), prepared = true)
        writes.write("a", 80, packet.copyOfRange(80, 155), prepared = true)
        assertArrayEquals(packet, writes.execute("a", apply = true))
        writes.write("b", 0, packet, prepared = true)
        assertNull("a cancelled long write gives nothing", writes.execute("b", apply = false))
    }

    @Test
    fun nothingGrowsPastAPacket() {
        val writes = FindWrites()
        assertTrue(writes.write("a", 60_000, ByteArray(20), prepared = true) is FindWrites.Outcome.Refused)
        assertTrue(writes.write("a", 0, ByteArray(400), prepared = false) is FindWrites.Outcome.Refused)
        writes.write("a", 0, ByteArray(10), prepared = true)
        assertTrue("a gap is refused", writes.write("a", 50, ByteArray(10), prepared = true) is FindWrites.Outcome.Refused)
        assertEquals(0, writes.waiting())
    }

    @Test
    fun fewSendersAreKept() {
        val writes = FindWrites()
        repeat(1000) { writes.write("sender-$it", 0, ByteArray(10), prepared = false) }
        assertEquals(FindWrites.SENDERS, writes.waiting())
        writes.forget("sender-999")
        assertEquals(FindWrites.SENDERS - 1, writes.waiting())
    }
}
