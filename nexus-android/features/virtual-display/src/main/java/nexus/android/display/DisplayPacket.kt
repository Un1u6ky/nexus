package nexus.android.display

import java.security.SecureRandom
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.math.max
import kotlin.math.min

// NXRD as the Mac, Windows, and Linux viewers speak it: the 28-byte header, the two parity packets of each group,
// the frame assembler, and the sealed session. The mobile device is a viewer of a desktop or virtual display.

object Nxrd {
    val MAGIC = "NXRD".toByteArray(Charsets.US_ASCII)
    /** Version 2: a hello carries a rotating id and a nonce, and each session has its own key. */
    const val VERSION = 2
    const val HEADER = 28
    const val MAX_DATAGRAM = 1200
    const val SEAL_OVERHEAD = 28
    const val MAX_PAYLOAD = MAX_DATAGRAM - HEADER - SEAL_OVERHEAD
    const val FEC_GROUP = 8
    const val SHARD = MAX_PAYLOAD - 2
    const val NONCE = 16
    const val PORT = 47623

    const val FLAG_KEYFRAME = 1
    /** On a hello: the viewer asks the host for a new virtual monitor; width and height are its screen in pixels. */
    const val FLAG_VIRTUAL_DISPLAY = 8

    const val VIDEO = 1
    const val REQUEST_KEYFRAME = 2
    const val MOUSE_MOVE = 3
    const val MOUSE_BUTTON = 4
    const val KEY = 5
    const val HELLO = 6
    const val ACCEPT = 7
    const val REJECT = 8
    const val SCROLL = 9
    const val PARITY = 10
    const val PARITY2 = 11
    const val CURSOR = 13
    const val PROBE = 14
    const val PRESENT = 15
    const val CHALLENGE = 16
    const val ANSWER = 17
    const val KEEPALIVE = 18

    /** Kinds that travel in the clear: everything else is sealed with the session key. */
    fun clear(kind: Int): Boolean = kind == HELLO || kind == CHALLENGE || kind == REJECT || kind == PROBE || kind == PRESENT
}

/** One NXRD datagram. Numbers that are unsigned 32-bit on the wire are kept in a Long. */
class DesktopPacket(
    val kind: Int,
    val flags: Int = 0,
    var session: Long = 0,
    val frameId: Long = 0,
    val fragmentIndex: Int = 0,
    val fragmentCount: Int = 1,
    val timestamp: Long = 0,
    val width: Int = 0,
    val height: Int = 0,
    val payload: ByteArray = ByteArray(0),
) {
    val isKeyframe: Boolean get() = flags and Nxrd.FLAG_KEYFRAME != 0

    fun header(): ByteArray {
        val bytes = ByteArray(Nxrd.HEADER)
        System.arraycopy(Nxrd.MAGIC, 0, bytes, 0, 4)
        bytes[4] = Nxrd.VERSION.toByte()
        bytes[5] = kind.toByte()
        put16(bytes, 6, flags)
        put32(bytes, 8, session)
        put32(bytes, 12, frameId)
        put16(bytes, 16, fragmentIndex)
        put16(bytes, 18, fragmentCount)
        put32(bytes, 20, timestamp)
        put16(bytes, 24, width)
        put16(bytes, 26, height)
        return bytes
    }

    fun encode(): ByteArray = header() + payload

    fun with(payload: ByteArray) = DesktopPacket(kind, flags, session, frameId, fragmentIndex, fragmentCount, timestamp, width, height, payload)

    companion object {
        fun decode(bytes: ByteArray, length: Int = bytes.size): DesktopPacket? {
            if (length < Nxrd.HEADER) return null
            for (index in 0 until 4) if (bytes[index] != Nxrd.MAGIC[index]) return null
            if (bytes[4].toInt() != Nxrd.VERSION) return null
            return DesktopPacket(
                kind = bytes[5].toInt() and 0xFF,
                flags = get16(bytes, 6),
                session = get32(bytes, 8),
                frameId = get32(bytes, 12),
                fragmentIndex = get16(bytes, 16),
                fragmentCount = get16(bytes, 18),
                timestamp = get32(bytes, 20),
                width = get16(bytes, 24),
                height = get16(bytes, 26),
                payload = bytes.copyOfRange(Nxrd.HEADER, length),
            )
        }

        /** The host's side, kept for the tests: a frame cut into fragments, each group of eight with two parities. */
        fun protectedVideoPackets(session: Long, frameId: Long, width: Int, height: Int, keyframe: Boolean, payload: ByteArray): List<DesktopPacket> {
            val chunks = max(1, (payload.size + Nxrd.SHARD - 1) / Nxrd.SHARD)
            val flags = if (keyframe) Nxrd.FLAG_KEYFRAME else 0
            val data = (0 until chunks).map { index ->
                val start = min(index * Nxrd.SHARD, payload.size)
                val end = min(start + Nxrd.SHARD, payload.size)
                DesktopPacket(Nxrd.VIDEO, flags, session, frameId, index, chunks, 0, width, height, payload.copyOfRange(start, end))
            }
            val out = ArrayList<DesktopPacket>()
            var index = 0
            while (index < data.size) {
                val group = data.subList(index, min(index + Nxrd.FEC_GROUP, data.size))
                out.addAll(group)
                out.add(parity(group, second = false))
                out.add(parity(group, second = true))
                index += Nxrd.FEC_GROUP
            }
            return out
        }

        private fun parity(group: List<DesktopPacket>, second: Boolean): DesktopPacket {
            val first = group[0]
            var finalLength = Nxrd.SHARD
            var mixed = ByteArray(0)
            for (packet in group) {
                if (packet.fragmentIndex + 1 == packet.fragmentCount) finalLength = packet.payload.size
                val coefficient = if (second) Gf256.exp[packet.fragmentIndex - first.fragmentIndex] else 1
                mixed = Gf256.xorMul(mixed, packet.payload, coefficient)
            }
            val payload = byteArrayOf((finalLength shr 8).toByte(), finalLength.toByte()) + mixed
            return DesktopPacket(if (second) Nxrd.PARITY2 else Nxrd.PARITY, first.flags, first.session, first.frameId, first.fragmentIndex, first.fragmentCount, first.timestamp, first.width, first.height, payload)
        }
    }
}

internal fun put16(bytes: ByteArray, at: Int, value: Int) {
    bytes[at] = (value shr 8).toByte()
    bytes[at + 1] = value.toByte()
}

internal fun put32(bytes: ByteArray, at: Int, value: Long) {
    bytes[at] = (value shr 24).toByte()
    bytes[at + 1] = (value shr 16).toByte()
    bytes[at + 2] = (value shr 8).toByte()
    bytes[at + 3] = value.toByte()
}

internal fun get16(bytes: ByteArray, at: Int): Int = ((bytes[at].toInt() and 0xFF) shl 8) or (bytes[at + 1].toInt() and 0xFF)

internal fun get32(bytes: ByteArray, at: Int): Long =
    ((bytes[at].toLong() and 0xFF) shl 24) or ((bytes[at + 1].toLong() and 0xFF) shl 16) or
        ((bytes[at + 2].toLong() and 0xFF) shl 8) or (bytes[at + 3].toLong() and 0xFF)

/** True when `incoming` comes after `current` on the wrapping 32-bit counter. */
internal fun newer(incoming: Long, current: Long): Boolean = ((incoming - current) and 0xFFFFFFFFL).toInt() > 0

internal object Gf256 {
    val exp = IntArray(512)
    private val log = IntArray(256)

    init {
        var value = 1
        for (index in 0 until 255) {
            exp[index] = value
            value = value shl 1
            if (value and 0x100 != 0) value = value xor 0x11d
        }
        for (index in 255 until 512) exp[index] = exp[index - 255]
        for (index in 0 until 255) log[exp[index]] = index
    }

    fun mul(left: Int, right: Int): Int = if (left == 0 || right == 0) 0 else exp[log[left] + log[right]]

    fun inv(value: Int): Int = exp[255 - log[value]]

    /** `acc` xor `part` times `coefficient`, grown to the longer of the two. */
    fun xorMul(acc: ByteArray, part: ByteArray, coefficient: Int): ByteArray {
        val out = if (acc.size < part.size) acc.copyOf(part.size) else acc
        for (offset in part.indices) {
            out[offset] = (out[offset].toInt() xor mul(part[offset].toInt() and 0xFF, coefficient)).toByte()
        }
        return out
    }
}

class AssembledFrame(val id: Long, val isKeyframe: Boolean, val width: Int, val height: Int, val payload: ByteArray)

/** Puts the fragments of the newest frame together and rebuilds up to two lost ones in each group of eight. */
class FrameAssembler {
    private var active = false
    private var sawFrame = false
    private var latestId = 0L
    private var frameId = 0L
    private var count = 0
    private var got = BooleanArray(0)
    private var parts = arrayOfNulls<ByteArray>(0)
    private var received = 0
    private var keyframe = false
    private var width = 0
    private var height = 0
    private val parity = HashMap<Int, ByteArray>()
    private val parity2 = HashMap<Int, ByteArray>()

    /** The last packet began a new frame while the one before was unfinished, or a frame number was skipped. */
    var lost = false
        private set

    fun ingest(packet: DesktopPacket): AssembledFrame? {
        lost = false
        if (packet.kind != Nxrd.VIDEO && packet.kind != Nxrd.PARITY && packet.kind != Nxrd.PARITY2) return null
        if (packet.fragmentCount <= 0 || packet.fragmentCount > 4096 || packet.fragmentIndex >= packet.fragmentCount) return null
        if (!sawFrame || newer(packet.frameId, latestId)) {
            if (active) lost = true
            if (sawFrame && packet.frameId != ((latestId + 1) and 0xFFFFFFFFL)) lost = true
            begin(packet)
            sawFrame = true
            latestId = packet.frameId
        } else if (!active || packet.frameId != frameId || packet.fragmentCount != count) {
            return null
        }
        when (packet.kind) {
            Nxrd.PARITY -> parity[packet.fragmentIndex] = packet.payload
            Nxrd.PARITY2 -> parity2[packet.fragmentIndex] = packet.payload
            else -> if (!got[packet.fragmentIndex]) {
                got[packet.fragmentIndex] = true
                parts[packet.fragmentIndex] = packet.payload
                received++
            }
        }
        if (packet.isKeyframe) keyframe = true
        if (packet.width != 0) width = packet.width
        if (packet.height != 0) height = packet.height
        recover()
        if (received != count) return null
        var size = 0
        for (part in parts) size += part!!.size
        val payload = ByteArray(size)
        var offset = 0
        for (part in parts) {
            System.arraycopy(part!!, 0, payload, offset, part.size)
            offset += part.size
        }
        active = false
        return AssembledFrame(frameId, keyframe, width, height, payload)
    }

    private fun begin(packet: DesktopPacket) {
        active = true
        frameId = packet.frameId
        count = packet.fragmentCount
        got = BooleanArray(count)
        parts = arrayOfNulls(count)
        parity.clear()
        parity2.clear()
        received = 0
        keyframe = packet.isKeyframe
        width = packet.width
        height = packet.height
    }

    private fun recover() {
        var start = 0
        while (start < count) {
            val end = min(start + Nxrd.FEC_GROUP, count)
            val missing = (start until end).filter { !got[it] }
            val xor = parity[start]
            val mixed = parity2[start]
            if (missing.size == 1 && (xor != null || mixed != null)) {
                val lostIndex = missing[0]
                val restored = if (xor != null) restoreXor(xor, start, end, lostIndex) else restoreMixed(mixed!!, start, end, lostIndex)
                fill(lostIndex, restored)
            } else if (missing.size == 2 && xor != null && mixed != null) {
                restoreTwo(xor, mixed, start, end, missing[0], missing[1])
            }
            start = end
        }
    }

    private fun fill(index: Int, bytes: ByteArray) {
        got[index] = true
        parts[index] = bytes
        received++
    }

    private fun lengthOf(index: Int, declared: Int, available: Int): Int =
        if (index == count - 1) min(declared, available) else min(Nxrd.SHARD, available)

    private fun restoreXor(payload: ByteArray, start: Int, end: Int, missing: Int): ByteArray {
        val declared = get16(payload, 0)
        var sum = payload.copyOfRange(2, payload.size)
        for (index in start until end) if (index != missing) sum = Gf256.xorMul(sum, parts[index]!!, 1)
        return sum.copyOf(lengthOf(missing, declared, sum.size))
    }

    private fun restoreMixed(payload: ByteArray, start: Int, end: Int, missing: Int): ByteArray {
        val declared = get16(payload, 0)
        var mixed = payload.copyOfRange(2, payload.size)
        for (index in start until end) if (index != missing) mixed = Gf256.xorMul(mixed, parts[index]!!, Gf256.exp[index - start])
        val inverse = Gf256.inv(Gf256.exp[missing - start])
        for (offset in mixed.indices) mixed[offset] = Gf256.mul(mixed[offset].toInt() and 0xFF, inverse).toByte()
        return mixed.copyOf(lengthOf(missing, declared, mixed.size))
    }

    private fun restoreTwo(xor: ByteArray, mixed: ByteArray, start: Int, end: Int, left: Int, right: Int) {
        val declared = get16(xor, 0)
        var sum = xor.copyOfRange(2, xor.size)
        var weighted = mixed.copyOfRange(2, mixed.size)
        for (index in start until end) {
            if (index == left || index == right) continue
            sum = Gf256.xorMul(sum, parts[index]!!, 1)
            weighted = Gf256.xorMul(weighted, parts[index]!!, Gf256.exp[index - start])
        }
        val leftCoefficient = Gf256.exp[left - start]
        val rightCoefficient = Gf256.exp[right - start]
        val denominator = Gf256.inv(leftCoefficient xor rightCoefficient)
        val width = max(sum.size, weighted.size)
        val leftBytes = ByteArray(width)
        val rightBytes = ByteArray(width)
        for (offset in 0 until width) {
            val p = if (offset < sum.size) sum[offset].toInt() and 0xFF else 0
            val q = if (offset < weighted.size) weighted[offset].toInt() and 0xFF else 0
            val l = Gf256.mul(q xor Gf256.mul(p, rightCoefficient), denominator)
            leftBytes[offset] = l.toByte()
            rightBytes[offset] = (p xor l).toByte()
        }
        fill(left, leftBytes.copyOf(lengthOf(left, declared, width)))
        fill(right, rightBytes.copyOf(lengthOf(right, declared, width)))
    }
}

/** One HEVC picture as MediaCodec takes it: Annex-B with four-byte start codes. */
class HevcUnit(val annexB: ByteArray, val parameterSets: List<ByteArray>, val irap: Boolean)

object Hevc {
    /** Every host sends Annex-B. A Mac of an older build may send its parameter sets and length-prefixed units. */
    fun unit(payload: ByteArray): HevcUnit? {
        val nals = if (startsAnnexB(payload)) splitAnnexB(payload) else splitPacked(payload) ?: return null
        if (nals.isEmpty()) return null
        val out = java.io.ByteArrayOutputStream(payload.size + nals.size * 4)
        val sets = ArrayList<ByteArray>()
        var irap = false
        for (nal in nals) {
            if (nal.isEmpty()) continue
            val type = (nal[0].toInt() shr 1) and 0x3F
            if (type in 32..34) sets.add(nal)
            if (type in 16..21) irap = true
            out.write(START)
            out.write(nal)
        }
        return HevcUnit(out.toByteArray(), sets, irap || sets.isNotEmpty())
    }

    /** The parameter sets as one Annex-B block, for MediaFormat's csd-0. */
    fun codecData(sets: List<ByteArray>): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        for (set in sets) {
            out.write(START)
            out.write(set)
        }
        return out.toByteArray()
    }

    private val START = byteArrayOf(0, 0, 0, 1)

    private fun startsAnnexB(bytes: ByteArray): Boolean =
        bytes.size >= 4 && bytes[0].toInt() == 0 && bytes[1].toInt() == 0 &&
            (bytes[2].toInt() == 1 || (bytes[2].toInt() == 0 && bytes[3].toInt() == 1))

    private fun findStart(bytes: ByteArray, from: Int): Int {
        var index = max(from, 0)
        while (index + 2 < bytes.size) {
            if (bytes[index].toInt() == 0 && bytes[index + 1].toInt() == 0) {
                if (bytes[index + 2].toInt() == 1) return index
                if (index + 3 < bytes.size && bytes[index + 2].toInt() == 0 && bytes[index + 3].toInt() == 1) return index
            }
            index++
        }
        return -1
    }

    private fun splitAnnexB(bytes: ByteArray): List<ByteArray> {
        val nals = ArrayList<ByteArray>()
        var index = 0
        while (index < bytes.size) {
            val start = findStart(bytes, index)
            if (start < 0) break
            val header = start + if (bytes[start + 2].toInt() == 1) 3 else 4
            val next = findStart(bytes, header).let { if (it < 0) bytes.size else it }
            if (header < next) nals.add(bytes.copyOfRange(header, next))
            index = next
        }
        return nals
    }

    /** A count byte, each parameter set after a two-byte length, then units after four-byte lengths. */
    private fun splitPacked(bytes: ByteArray): List<ByteArray>? {
        if (bytes.isEmpty()) return null
        val nals = ArrayList<ByteArray>()
        var offset = 1
        repeat(bytes[0].toInt() and 0xFF) {
            if (offset + 2 > bytes.size) return null
            val length = get16(bytes, offset)
            offset += 2
            if (offset + length > bytes.size) return null
            nals.add(bytes.copyOfRange(offset, offset + length))
            offset += length
        }
        while (offset + 4 <= bytes.size) {
            val length = get32(bytes, offset).toInt()
            offset += 4
            if (length <= 0 || offset + length > bytes.size) return null
            nals.add(bytes.copyOfRange(offset, offset + length))
            offset += length
        }
        return nals
    }
}

/** AES-256-GCM over the payload with the 28-byte header as extra data: nonce, ciphertext, tag. */
object UdpSeal {
    private val random = SecureRandom()

    fun seal(key: ByteArray, extra: ByteArray, plain: ByteArray): ByteArray? = runCatching {
        val nonce = ByteArray(12).also(random::nextBytes)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(extra)
        nonce + cipher.doFinal(plain)
    }.getOrNull()

    fun open(key: ByteArray, extra: ByteArray, sealed: ByteArray): ByteArray? {
        if (key.size != 32 || sealed.size < 28) return null
        return runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, sealed, 0, 12))
            cipher.updateAAD(extra)
            cipher.doFinal(sealed, 12, sealed.size - 12)
        }.getOrNull()
    }

    fun protect(packet: DesktopPacket, key: ByteArray?): DesktopPacket {
        if (key == null || key.size != 32 || Nxrd.clear(packet.kind)) return packet
        val sealed = seal(key, packet.header(), packet.payload) ?: return packet
        return packet.with(sealed)
    }

    fun reveal(packet: DesktopPacket, key: ByteArray?): DesktopPacket? {
        if (Nxrd.clear(packet.kind)) return packet
        if (key == null) return null
        return open(key, packet.header(), packet.payload)?.let(packet::with)
    }
}

object Handshake {
    private val random = SecureRandom()

    fun nonce(): ByteArray = ByteArray(Nxrd.NONCE).also(random::nextBytes)

    /** A hello: the viewer's rotating id as 36 characters, then its nonce. */
    fun hello(id: UUID, nonce: ByteArray): ByteArray = id.toString().lowercase().toByteArray(Charsets.US_ASCII) + nonce

    /** The salt of the core's key for one session: "NXRD", the viewer's nonce, the host's nonce. */
    fun context(viewer: ByteArray, host: ByteArray): ByteArray = "NXRD".toByteArray(Charsets.US_ASCII) + viewer + host

    /** The probe payload: the viewer's rotating id, then 65 zero bytes where a key once went. */
    fun probe(id: UUID): ByteArray = id.toString().uppercase().toByteArray(Charsets.US_ASCII) + ByteArray(65)

    /** The answer to a probe: the host's rotating id and its mode, empty or "display". */
    fun present(payload: ByteArray): Pair<UUID, String>? {
        if (payload.size < 36 || payload.size > 64) return null
        val id = runCatching { UUID.fromString(String(payload, 0, 36, Charsets.UTF_8)) }.getOrNull() ?: return null
        return id to String(payload, 36, payload.size - 36, Charsets.UTF_8)
    }
}

/** The numbers behind the phone as a display. */
object DisplayPlan {
    /** The phone's screen in pixels, turned landscape and fitted to what hosts accept: 640×480 to 3840×2160, even. */
    fun size(width: Int, height: Int): Pair<Int, Int> {
        val long = max(width, height)
        val short = min(width, height)
        if (long <= 0 || short <= 0) return 1920 to 1080
        val scale = minOf(1.0, 3840.0 / long, 2160.0 / short)
        // Multiples of 8: a phone's hardware HEVC decoder (Snapdragon 720G, for one) refuses other widths.
        return max(640, Math.round(long * scale).toInt() and 7.inv()) to max(480, Math.round(short * scale).toInt() and 7.inv())
    }

    /** Preserves the panel proportions while fitting a decoder's reported frame-size limits. */
    fun compatibleSize(width: Int, height: Int, supports: (Int, Int) -> Boolean): Pair<Int, Int>? {
        val (w, h) = size(width, height)
        return sequenceOf(w to h, 2560 to 1440, 1920 to 1088, 1600 to 900, 1280 to 720, 960 to 540, 640 to 480)
            .map { (limitW, limitH) ->
                val scale = minOf(1.0, limitW.toDouble() / w, limitH.toDouble() / h)
                max(640, (w * scale).toInt() and 7.inv()) to max(480, (h * scale).toInt() and 7.inv())
            }
            .distinct()
            .firstOrNull { (candidateW, candidateH) -> supports(candidateW, candidateH) }
    }

    /** Each IPv4 address the file session knows for a trusted computer. */
    fun targets(computers: List<Pair<UUID, String>>): List<Pair<UUID, String>> =
        computers.flatMap { (id, hosts) -> hosts.split(",").map { it.trim() }.filter(::isIpv4).map { id to it } }

    fun isIpv4(host: String): Boolean {
        val octets = host.split(".")
        return octets.size == 4 && octets.all { octet -> octet.toIntOrNull()?.let { it in 0..255 && it.toString() == octet } == true }
    }

    /** The Linux host reads a whole number of wheel notches (120) as notches; a finger never sends one. */
    fun scrollDelta(pixels: Int): Short {
        var value = pixels.coerceIn(-32_000, 32_000)
        if (value != 0 && value % 120 == 0) value += if (value > 0) -1 else 1
        return value.toShort()
    }

    /** A point of the view as a pixel of the computer's picture. */
    fun framePosition(x: Float, y: Float, viewWidth: Float, viewHeight: Float, frameWidth: Int, frameHeight: Int): Pair<Int, Int> {
        if (viewWidth <= 0 || viewHeight <= 0 || frameWidth <= 0 || frameHeight <= 0) return 0 to 0
        val nx = (x / viewWidth).coerceIn(0f, 1f)
        val ny = (y / viewHeight).coerceIn(0f, 1f)
        return min((nx * frameWidth).toInt(), frameWidth - 1) to min((ny * frameHeight).toInt(), frameHeight - 1)
    }
}

/** What a finger on the phone does to the computer's pointer. Points are in the view, from the top left. */
sealed class TouchAction {
    data class Move(val x: Float, val y: Float) : TouchAction()
    /** Button 0 is the left one, 1 the right one, as in NXRD. */
    data class Button(val button: Int, val down: Boolean, val x: Float, val y: Float) : TouchAction()
    /** Positive moves the content down, the way a finger drags it. */
    data class Scroll(val delta: Short) : TouchAction()
    /** Three fingers: show or hide the bar with Disconnect. */
    data object Menu : TouchAction()
}

/**
 * The phone's screen as a mouse, as on the iPhone. A tap clicks, a drag holds the left button, a finger held still
 * for half a second right-clicks, two fingers scroll, and three fingers bring up the bar.
 */
class TouchMouse(private val slop: Float, private val scale: Float = 1f) {
    private sealed class Phase {
        data object Idle : Phase()
        data class Pending(val x: Float, val y: Float, val since: Long) : Phase()
        data object Dragging : Phase()
        data class Scrolling(val y: Float) : Phase()
        /** The gesture already did what it does; the rest is ignored until every finger is up. */
        data object Done : Phase()
    }

    private var phase: Phase = Phase.Idle
    private var scrollRest = 0f

    val pending: Boolean get() = phase is Phase.Pending

    /** Fingers on the screen changed or moved. `x` and `y` are the middle of the fingers that are down. */
    fun touches(fingers: Int, x: Float, y: Float, atMillis: Long): List<TouchAction> {
        if (fingers >= 3) {
            val actions = release(x, y)
            if (phase == Phase.Done) return actions
            phase = Phase.Done
            return actions + TouchAction.Menu
        }
        if (fingers == 2) {
            return when (val current = phase) {
                is Phase.Scrolling -> {
                    scrollRest += (y - current.y) * scale
                    phase = Phase.Scrolling(y)
                    val whole = scrollRest.toInt()
                    if (whole == 0) {
                        emptyList()
                    } else {
                        scrollRest -= whole
                        listOf(TouchAction.Scroll(DisplayPlan.scrollDelta(whole)))
                    }
                }
                Phase.Done -> emptyList()
                else -> {
                    val actions = release(x, y)
                    scrollRest = 0f
                    phase = Phase.Scrolling(y)
                    actions
                }
            }
        }
        if (fingers != 1) return emptyList()
        return when (val current = phase) {
            Phase.Idle -> {
                phase = Phase.Pending(x, y, atMillis)
                listOf(TouchAction.Move(x, y))
            }
            is Phase.Pending -> {
                if (Math.hypot((x - current.x).toDouble(), (y - current.y).toDouble()) <= slop) {
                    emptyList()
                } else {
                    phase = Phase.Dragging
                    listOf(TouchAction.Button(0, true, current.x, current.y), TouchAction.Move(x, y))
                }
            }
            Phase.Dragging -> listOf(TouchAction.Move(x, y))
            else -> emptyList()
        }
    }

    /** Every finger is up. */
    fun ended(x: Float, y: Float): List<TouchAction> {
        val current = phase
        phase = Phase.Idle
        return when (current) {
            is Phase.Pending -> listOf(TouchAction.Button(0, true, current.x, current.y), TouchAction.Button(0, false, current.x, current.y))
            Phase.Dragging -> listOf(TouchAction.Move(x, y), TouchAction.Button(0, false, x, y))
            else -> emptyList()
        }
    }

    /** Called a few times a second while a finger rests: held still for half a second, it right-clicks. */
    fun tick(atMillis: Long): List<TouchAction> {
        val current = phase as? Phase.Pending ?: return emptyList()
        if (atMillis - current.since < HOLD_MILLIS) return emptyList()
        phase = Phase.Done
        return listOf(TouchAction.Button(1, true, current.x, current.y), TouchAction.Button(1, false, current.x, current.y))
    }

    private fun release(x: Float, y: Float): List<TouchAction> =
        if (phase == Phase.Dragging) listOf(TouchAction.Button(0, false, x, y)) else emptyList()

    companion object {
        const val HOLD_MILLIS = 500L
    }
}
