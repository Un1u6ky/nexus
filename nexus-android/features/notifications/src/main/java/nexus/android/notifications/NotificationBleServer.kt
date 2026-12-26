package nexus.android.notifications

import java.nio.ByteBuffer
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.ArrayDeque
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** iPad receives notifications and quiet state; the phone subscription is quiet-only. */
class NotificationBleServer {
    var resolve: (UUID) -> UUID = { it }
    var key: (UUID, ByteArray) -> ByteArray? = { _, _ -> null }
    var enabled: () -> Boolean = { false }
    var quietState: () -> String? = { null }
    var receiveQuiet: (UUID, Boolean, Long) -> Unit = { _, _, _ -> }
    var onQuietMissing: () -> Unit = {}
    var transmit: (String, ByteArray) -> Boolean = { _, _ -> false }
    var disconnect: (String) -> Unit = {}

    private class Event(val json: String, val at: Long, val quiet: Boolean = false) {
        val delivered = HashSet<UUID>()
    }
    private data class Piece(val bytes: ByteArray, val finalEvent: Event? = null)
    private class Link {
        var quietOnly = false
        var peer: UUID? = null
        var context: ByteArray? = null
        var secret: ByteArray? = null
        var authenticated = false
        var sequence = 0L
        var received = 0L
        var quietPacket = byteArrayOf()
        var mtu = 23
        val queue = ArrayDeque<Piece>()
        val queued = HashSet<Event>()
    }

    private val random = SecureRandom()
    private val links = LinkedHashMap<String, Link>()
    private val history = ArrayDeque<Event>()
    private var sending: Pair<String, Piece>? = null

    fun subscribed(address: String, on: Boolean) {
        if (!on) { forget(address); return }
        if (links.size >= 8 && address !in links) { disconnect(address); return }
        // A repeated CCCD write may occur after iPadOS restores its central.
        links.getOrPut(address) { Link() }
    }

    fun mtu(address: String, value: Int) { links[address]?.mtu = value.coerceIn(23, 247) }

    fun forget(address: String) {
        links.remove(address)
        if (sending?.first == address) sending = null
        pump()
    }

    fun reset() {
        links.clear()
        sending = null
        history.clear()
    }

    fun sharingDisabled() = cancelQueued(false)

    fun quietChanged() {
        val json = quietState() ?: return cancelQueued(true)
        if (links.values.none { it.authenticated }) onQuietMissing()
        val event = Event(json, System.currentTimeMillis(), quiet = true)
        links.values.forEach { enqueue(it, event) }
        pump()
    }

    private fun cancelQueued(quiet: Boolean) {
        if (!quiet) history.clear()
        val pending = links.filterValues { link -> link.queued.any { it.quiet == quiet } || (quiet && link.quietOnly) }.keys.toList()
        pending.forEach { address ->
            links.remove(address)
            disconnect(address)
        }
        if (sending?.first in pending) sending = null
        pump()
    }

    fun write(address: String, value: ByteArray) {
        val link = links[address] ?: return
        when (value.firstOrNull()?.toInt()) {
            HELLO, QUIET_HELLO -> {
                if (value.size != 17) { disconnect(address); return }
                val quietOnly = value[0].toInt() == QUIET_HELLO
                val id = ByteBuffer.wrap(value, 1, 16).let { UUID(it.long, it.long) }
                val peer = resolve(id)
                val nonce = ByteArray(16).also(random::nextBytes)
                val context = if (quietOnly) "NEXUS-BLE-QUIET-1".toByteArray(Charsets.US_ASCII) + nonce else context(nonce)
                val secret = key(peer, context) ?: run { disconnect(address); return }
                link.quietOnly = quietOnly
                link.peer = peer
                link.context = context
                link.secret = secret
                link.authenticated = false
                link.sequence = 0
                link.received = 0
                link.quietPacket = byteArrayOf()
                link.queue.clear()
                link.queued.clear()
                link.queue.add(Piece(byteArrayOf(CHALLENGE.toByte()) + nonce))
            }
            PROOF -> {
                val secret = link.secret ?: return
                val role = if (link.quietOnly) "iphone" else "ipad"
                if (link.authenticated || value.size != 17 || !MessageDigest.isEqual(proof(secret, role), value.copyOfRange(1, value.size))) {
                    disconnect(address); return
                }
                link.authenticated = true
                link.queue.add(Piece(byteArrayOf(READY.toByte()) + proof(secret, "android")))
                quietState()?.let { enqueue(link, Event(it, System.currentTimeMillis(), quiet = true)) }
                if (!link.quietOnly && enabled()) {
                    expire()
                    history.forEach { enqueue(link, it) }
                }
            }
            8, 9, 10 -> {
                if (!link.authenticated || value.size != 17) return
                val part = value[0].toInt() - 8
                if (part == 0) link.quietPacket = byteArrayOf()
                if (link.quietPacket.size != part * 16) return
                link.quietPacket += value.copyOfRange(1, 17)
                if (part != 2) return
                val packet = link.quietPacket
                link.quietPacket = byteArrayOf()
                val peer = link.peer ?: return
                val context = link.context ?: return
                val secret = link.secret ?: return
                if (quietState() == null || !MessageDigest.isEqual(secret, key(peer, context))) return
                val body = runCatching {
                    Cipher.getInstance("AES/GCM/NoPadding").run {
                        init(Cipher.DECRYPT_MODE, SecretKeySpec(secret, "AES"), GCMParameterSpec(128, packet, 0, 12))
                        updateAAD("NEXUS-IOS-QUIET-1".toByteArray(Charsets.US_ASCII))
                        ByteBuffer.wrap(doFinal(packet, 12, 36))
                    }
                }.getOrNull() ?: return
                val sequence = body.long
                val since = body.long
                val on = body.int
                if (sequence <= link.received || since < 0 || on !in 0..1) return
                link.received = sequence
                receiveQuiet(peer, on == 1, since)
                return
            }
            else -> return
        }
        pump()
    }

    fun publish(json: String) {
        if (!enabled() || json.toByteArray(Charsets.UTF_8).size > MAX_JSON) return
        expire()
        val event = Event(json, System.currentTimeMillis())
        history.add(event)
        while (history.size > 20) history.removeFirst()
        links.values.filterNot { it.quietOnly }.forEach { enqueue(it, event) }
        pump()
    }

    private fun expire() {
        val now = System.currentTimeMillis()
        while (history.peekFirst()?.let { now - it.at > 120_000L } == true) history.removeFirst()
    }

    private fun enqueue(link: Link, event: Event) {
        val peer = link.peer ?: return
        val context = link.context ?: return
        val secret = link.secret ?: return
        if (!link.authenticated || peer in event.delivered || event in link.queued) return
        if (link.queued.count { it.quiet == event.quiet } >= 20) return
        val current = key(peer, context) ?: return
        if (!MessageDigest.isEqual(secret, current)) return
        val nonce = ByteArray(12).also(random::nextBytes)
        val body = ByteBuffer.allocate(8 + event.json.toByteArray(Charsets.UTF_8).size)
            .putLong(++link.sequence).put(event.json.toByteArray(Charsets.UTF_8)).array()
        val packet = nonce + seal(secret, nonce, body)
        val capacity = link.mtu - 3
        var offset = 0
        while (offset < packet.size) {
            val header = if (offset == 0) byteArrayOf(START.toByte(), (packet.size shr 8).toByte(), packet.size.toByte()) else byteArrayOf(MORE.toByte())
            val end = minOf(packet.size, offset + capacity - header.size)
            link.queue.add(Piece(header + packet.copyOfRange(offset, end), if (end == packet.size) event else null))
            offset = end
        }
        link.queued.add(event)
    }

    private fun pump() {
        if (sending != null) return
        val entry = links.entries.firstOrNull { it.value.queue.isNotEmpty() } ?: return
        val link = entry.value
        val peer = link.peer
        val context = link.context
        val secret = link.secret
        if (peer == null || context == null || secret == null || key(peer, context)?.let { MessageDigest.isEqual(secret, it) } != true) {
            links.remove(entry.key)
            disconnect(entry.key)
            pump()
            return
        }
        val piece = link.queue.removeFirst()
        sending = entry.key to piece
        if (!transmit(entry.key, piece.bytes)) {
            sending = null
            links.remove(entry.key)
            disconnect(entry.key)
            pump()
        }
    }

    fun sent(address: String, success: Boolean) {
        val (expected, piece) = sending ?: return
        if (address != expected) return
        sending = null
        val link = links[address]
        if (!success || link == null) {
            links.remove(address)
            disconnect(address)
        } else if (piece.finalEvent != null) {
            link.peer?.let { piece.finalEvent.delivered.add(it) }
            link.queued.remove(piece.finalEvent)
        }
        pump()
    }

    companion object {
        const val HELLO = 1
        const val CHALLENGE = 2
        const val PROOF = 3
        const val START = 4
        const val MORE = 5
        const val READY = 6
        const val QUIET_HELLO = 7
        const val MAX_JSON = 16_384
        fun context(nonce: ByteArray): ByteArray = "NEXUS-BLE-NOTIFY-1".toByteArray(Charsets.US_ASCII) + nonce
        fun proof(key: ByteArray, role: String): ByteArray = Mac.getInstance("HmacSHA256").run {
            init(SecretKeySpec(key, "HmacSHA256")); doFinal(role.toByteArray(Charsets.US_ASCII)).copyOf(16)
        }
        fun seal(key: ByteArray, nonce: ByteArray, bytes: ByteArray): ByteArray = Cipher.getInstance("AES/GCM/NoPadding").run {
            init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce)); doFinal(bytes)
        }
    }
}
