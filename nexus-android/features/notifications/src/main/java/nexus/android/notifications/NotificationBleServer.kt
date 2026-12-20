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

/** Encrypted Android-to-iPad notification channel. The GATT adapter supplies reliable, ordered indications. */
class NotificationBleServer {
    var resolve: (UUID) -> UUID = { it }
    var key: (UUID, ByteArray) -> ByteArray? = { _, _ -> null }
    var enabled: () -> Boolean = { false }
    var transmit: (String, ByteArray) -> Boolean = { _, _ -> false }
    var disconnect: (String) -> Unit = {}

    private class Event(val json: String, val at: Long, val delivered: MutableSet<UUID> = HashSet())
    private data class Piece(val bytes: ByteArray, val finalEvent: Event? = null)
    private class Link {
        var peer: UUID? = null
        var context: ByteArray? = null
        var secret: ByteArray? = null
        var authenticated = false
        var sequence = 0L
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

    fun sharingDisabled() {
        history.clear()
        val pending = links.filterValues { it.queued.isNotEmpty() }.keys.toList()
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
            HELLO -> {
                if (value.size != 17) { disconnect(address); return }
                val id = ByteBuffer.wrap(value, 1, 16).let { UUID(it.long, it.long) }
                val peer = resolve(id)
                val nonce = ByteArray(16).also(random::nextBytes)
                val context = context(nonce)
                val secret = key(peer, context) ?: run { disconnect(address); return }
                link.peer = peer
                link.context = context
                link.secret = secret
                link.authenticated = false
                link.sequence = 0
                link.queue.clear()
                link.queued.clear()
                link.queue.add(Piece(byteArrayOf(CHALLENGE.toByte()) + nonce))
            }
            PROOF -> {
                val secret = link.secret ?: return
                if (link.authenticated || value.size != 17 || !MessageDigest.isEqual(proof(secret, "ipad"), value.copyOfRange(1, value.size))) {
                    disconnect(address); return
                }
                link.authenticated = true
                link.queue.add(Piece(byteArrayOf(READY.toByte()) + proof(secret, "android")))
                expire()
                history.forEach { enqueue(link, it) }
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
        links.values.forEach { enqueue(it, event) }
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
        if (!enabled() || !link.authenticated || peer in event.delivered || event in link.queued || link.queued.size >= 20) return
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
