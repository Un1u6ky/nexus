package nexus.android.display

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.UUID

class DisplayPacketTest {
    @Test
    fun headerRoundTrips() {
        val packet = DesktopPacket(Nxrd.HELLO, Nxrd.FLAG_VIRTUAL_DISPLAY, session = 0xFFFF_FFF0L, frameId = 7, width = 2400, height = 1080, payload = byteArrayOf(1, 2, 3))
        val bytes = packet.encode()
        assertEquals(31, bytes.size)
        assertEquals('N'.code.toByte(), bytes[0])
        assertEquals(2.toByte(), bytes[4])
        val back = DesktopPacket.decode(bytes)!!
        assertEquals(Nxrd.HELLO, back.kind)
        assertEquals(Nxrd.FLAG_VIRTUAL_DISPLAY, back.flags)
        assertEquals(0xFFFF_FFF0L, back.session)
        assertEquals(2400, back.width)
        assertEquals(1080, back.height)
        assertArrayEquals(byteArrayOf(1, 2, 3), back.payload)
        // Version 1 is dropped.
        bytes[4] = 1
        assertNull(DesktopPacket.decode(bytes))
    }

    @Test
    fun framesSurviveTwoLostFragmentsInAGroup() {
        val payload = ByteArray(20_000) { (it % 251).toByte() }
        val packets = DesktopPacket.protectedVideoPackets(7, 3, 2400, 1080, true, payload)
        val assembler = FrameAssembler()
        var frame: AssembledFrame? = null
        packets.forEachIndexed { index, packet ->
            if (index != 0 && index != 2) assembler.ingest(packet)?.let { frame = it }
        }
        assertNotNull(frame)
        assertArrayEquals(payload, frame!!.payload)
        assertTrue(frame!!.isKeyframe)
        assertEquals(2400, frame!!.width)
    }

    @Test
    fun oneLostFragmentComesBackFromEitherParity() {
        val payload = ByteArray(5_000) { (it * 7).toByte() }
        for (skipXor in listOf(false, true)) {
            val packets = DesktopPacket.protectedVideoPackets(1, 9, 1920, 1080, false, payload)
            val assembler = FrameAssembler()
            var frame: AssembledFrame? = null
            // The last data fragment is lost, and one of the two parities.
            val lastData = packets.indexOfLast { it.kind == Nxrd.VIDEO }
            packets.forEachIndexed { index, packet ->
                val dropped = index == lastData || (skipXor && packet.kind == Nxrd.PARITY) || (!skipXor && packet.kind == Nxrd.PARITY2)
                if (!dropped) assembler.ingest(packet)?.let { frame = it }
            }
            assertArrayEquals(payload, frame!!.payload)
        }
    }

    @Test
    fun aSkippedFrameCountsAsALoss() {
        val assembler = FrameAssembler()
        DesktopPacket.protectedVideoPackets(1, 1, 640, 480, true, ByteArray(10)).forEach { assembler.ingest(it) }
        assertFalse(assembler.lost)
        assembler.ingest(DesktopPacket.protectedVideoPackets(1, 3, 640, 480, false, ByteArray(10)).first())
        assertTrue(assembler.lost)
    }

    @Test
    fun sealingUsesTheHeaderAsExtraData() {
        val key = ByteArray(32) { 7 }
        val packet = DesktopPacket(Nxrd.MOUSE_MOVE, session = 5, frameId = 1, width = 10, height = 20)
        val sealed = UdpSeal.protect(packet, key)
        assertEquals(Nxrd.SEAL_OVERHEAD, sealed.payload.size)
        val opened = UdpSeal.reveal(DesktopPacket.decode(sealed.encode())!!, key)
        assertNotNull(opened)
        // Another session number in the header does not open.
        sealed.session = 6
        assertNull(UdpSeal.reveal(sealed, key))
        // A hello stays open: the host reads the rotating id before any key exists.
        val hello = DesktopPacket(Nxrd.HELLO, payload = Handshake.hello(UUID.randomUUID(), Handshake.nonce()))
        assertArrayEquals(hello.payload, UdpSeal.protect(hello, key).payload)
        assertEquals(52, hello.payload.size)
    }

    @Test
    fun probeAnswerNamesTheHostAndItsMode() {
        val id = UUID.randomUUID()
        val answer = Handshake.present(id.toString().uppercase().toByteArray() + "display".toByteArray())
        assertEquals(id, answer!!.first)
        assertEquals("display", answer.second)
        assertEquals(101, Handshake.probe(id).size)
        assertNull(Handshake.present(ByteArray(10)))
    }

    @Test
    fun hevcFromAnnexBAndFromLengths() {
        val vps = byteArrayOf(0x40, 1, 2)
        val idr = byteArrayOf(0x26, 9, 9, 9)
        val annexB = byteArrayOf(0, 0, 0, 1) + vps + byteArrayOf(0, 0, 1) + idr
        val unit = Hevc.unit(annexB)!!
        assertTrue(unit.irap)
        assertEquals(1, unit.parameterSets.size)
        assertArrayEquals(byteArrayOf(0, 0, 0, 1) + vps + byteArrayOf(0, 0, 0, 1) + idr, unit.annexB)
        // A packed payload: one parameter set after a two-byte length, then a unit after a four-byte length.
        val trail = byteArrayOf(0x02, 5, 5)
        val packed = byteArrayOf(1, 0, 3) + vps + byteArrayOf(0, 0, 0, 3) + trail
        val other = Hevc.unit(packed)!!
        assertEquals(1, other.parameterSets.size)
        assertArrayEquals(byteArrayOf(0, 0, 0, 1) + vps + byteArrayOf(0, 0, 0, 1) + trail, other.annexB)
        // A trailing picture alone is not a keyframe.
        assertFalse(Hevc.unit(byteArrayOf(0, 0, 1) + trail)!!.irap)
    }

    @Test
    fun displaySizeIsTheScreenInLandscape() {
        assertEquals(2400 to 1080, DisplayPlan.size(1080, 2400))
        assertEquals(2400 to 1080, DisplayPlan.size(2401, 1081))
        assertEquals(3840 to 2160, DisplayPlan.size(7680, 4320))
        assertEquals(1920 to 1080, DisplayPlan.size(0, 0))
        // 2400 less two strips of 102 beside the cut-out: the decoder takes 2192, not 2196.
        assertEquals(2192 to 1080, DisplayPlan.size(2196, 1080))
    }

    @Test
    fun monitorFitsHardwareDecoderWithoutChangingAspect() {
        assertEquals(1808 to 1088, DisplayPlan.compatibleSize(2000, 1200) { w, h -> w <= 1920 && h <= 1088 })
        assertEquals(2000 to 1200, DisplayPlan.compatibleSize(2000, 1200) { _, _ -> true })
        assertNull(DisplayPlan.compatibleSize(2000, 1200) { _, _ -> false })
    }

    @Test
    fun targetsAreIpv4Addresses() {
        val id = UUID.randomUUID()
        assertEquals(listOf(id to "192.168.2.36", id to "100.64.0.2"), DisplayPlan.targets(listOf(id to "192.168.2.36, fe80::1, 100.64.0.2")))
        assertFalse(DisplayPlan.isIpv4("192.168.02.1"))
        assertEquals(119.toShort(), DisplayPlan.scrollDelta(120))
        assertEquals(37.toShort(), DisplayPlan.scrollDelta(37))
    }

    @Test
    fun touchesBecomeTheMouse() {
        val tap = TouchMouse(slop = 10f)
        assertEquals(listOf(TouchAction.Move(100f, 50f)), tap.touches(1, 100f, 50f, 0))
        assertEquals(emptyList<TouchAction>(), tap.touches(1, 104f, 53f, 50))
        assertEquals(listOf(TouchAction.Button(0, true, 100f, 50f), TouchAction.Button(0, false, 100f, 50f)), tap.ended(104f, 53f))

        val drag = TouchMouse(slop = 10f)
        drag.touches(1, 10f, 10f, 0)
        assertEquals(listOf(TouchAction.Button(0, true, 10f, 10f), TouchAction.Move(40f, 10f)), drag.touches(1, 40f, 10f, 100))
        assertEquals(emptyList<TouchAction>(), drag.tick(2000))
        assertEquals(listOf(TouchAction.Move(90f, 20f), TouchAction.Button(0, false, 90f, 20f)), drag.ended(90f, 20f))

        val hold = TouchMouse(slop = 10f)
        hold.touches(1, 30f, 30f, 1000)
        assertEquals(emptyList<TouchAction>(), hold.tick(1300))
        assertEquals(listOf(TouchAction.Button(1, true, 30f, 30f), TouchAction.Button(1, false, 30f, 30f)), hold.tick(1500))
        assertEquals(emptyList<TouchAction>(), hold.ended(30f, 30f))

        val scroll = TouchMouse(slop = 10f, scale = 1f)
        scroll.touches(1, 50f, 50f, 0)
        assertEquals(emptyList<TouchAction>(), scroll.touches(2, 50f, 50f, 20))
        assertEquals(listOf(TouchAction.Scroll(30)), scroll.touches(2, 50f, 80f, 40))
        assertEquals(emptyList<TouchAction>(), scroll.touches(1, 90f, 90f, 60))
        assertEquals(emptyList<TouchAction>(), scroll.ended(90f, 90f))

        val menu = TouchMouse(slop = 10f)
        menu.touches(1, 10f, 10f, 0)
        menu.touches(1, 60f, 10f, 10)
        assertEquals(listOf(TouchAction.Button(0, false, 60f, 10f), TouchAction.Menu), menu.touches(3, 60f, 10f, 20))
        assertEquals(emptyList<TouchAction>(), menu.touches(3, 70f, 10f, 30))
    }
}
