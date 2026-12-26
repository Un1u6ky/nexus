package nexus.android.notifications

import org.junit.Assert.*
import org.junit.Test
import java.nio.ByteBuffer
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

class NotificationBleServerTest {
    private val peer = UUID.randomUUID()
    private val secret = ByteArray(32) { it.toByte() }
    private val address = "tablet"
    private val messages = mutableListOf<ByteArray>()
    private val disconnected = mutableListOf<String>()
    private val server = NotificationBleServer().apply {
        enabled = { true }
        key = { id, _ -> secret.takeIf { id == peer } }
        transmit = { _, bytes -> messages.add(bytes); true }
        disconnect = { disconnected.add(it) }
    }

    private fun hello(id: UUID): ByteArray = ByteBuffer.allocate(17).put(1).putLong(id.mostSignificantBits).putLong(id.leastSignificantBits).array()

    @Test fun wireMatchesSwift() {
        val nonce = ByteArray(12) { it.toByte() }
        val json = """{"feature":"notifications"}""".toByteArray()
        val body = ByteBuffer.allocate(8 + json.size).putLong(1).put(json).array()
        val result = nonce + NotificationBleServer.seal(secret, nonce, body)
        assertEquals("000102030405060708090a0b4702d61bc5e5c21af663f1eed09d0d1fe6f4bd169e142b155e0e86e469006fdc7232d32a3abefb750e0d53e0a1ff3bfbb96dbe", result.joinToString("") { "%02x".format(it) })
        assertEquals("7175581e9f94a9fe8d2a65007e507aa8", NotificationBleServer.proof(secret, "ipad").joinToString("") { "%02x".format(it) })
    }

    @Test fun quietWritesRequireAuthenticationSharingAndFreshSequence() {
        val received = mutableListOf<Triple<UUID, Boolean, Long>>()
        server.receiveQuiet = { id, on, since -> received.add(Triple(id, on, since)) }
        server.quietState = { "state" }
        fun write(sequence: Long, corrupt: Boolean = false) {
            val nonce = ByteArray(12) { it.toByte() }
            val packet = nonce + Cipher.getInstance("AES/GCM/NoPadding").run {
                init(Cipher.ENCRYPT_MODE, SecretKeySpec(secret, "AES"), GCMParameterSpec(128, nonce))
                updateAAD("NEXUS-IOS-QUIET-1".toByteArray())
                doFinal(ByteBuffer.allocate(20).putLong(sequence).putLong(42).putInt(1).array())
            }
            if (corrupt) packet[0] = 1
            repeat(3) { server.write(address, byteArrayOf((8 + it).toByte()) + packet.copyOfRange(it * 16, it * 16 + 16)) }
        }
        server.subscribed(address, true)
        server.write(address, hello(peer).also { it[0] = 7 })
        write(1)
        assertTrue(received.isEmpty())
        server.sent(address, true)
        server.write(address, byteArrayOf(3) + NotificationBleServer.proof(secret, "iphone"))
        write(1, true)
        assertTrue(received.isEmpty())
        write(1)
        write(1)
        server.quietState = { null }
        write(2)
        server.quietState = { "state" }
        server.key = { _, _ -> null }
        write(3)
        assertEquals(listOf(Triple(peer, true, 42L)), received)
    }

    @Test fun onlyAuthenticatedTabletReceivesEncryptedNotification() {
        server.subscribed(address, true)
        server.write(address, hello(peer))
        assertEquals(2, messages.single().first().toInt())
        server.sent(address, true)
        val json = """{"feature":"notifications","kind":"post","title":"Your code is 482913"}"""
        server.publish(json)
        assertEquals(1, messages.size)
        server.write(address, byteArrayOf(3) + NotificationBleServer.proof(secret, "ipad"))
        assertEquals(6, messages.last().first().toInt())
        assertArrayEquals(NotificationBleServer.proof(secret, "android"), messages.last().copyOfRange(1, 17))
        // Every indication must be confirmed before the next piece is sent, including on the default MTU.
        repeat(30) { server.sent(address, true) }
        val frames = messages.drop(2)
        assertTrue(frames.size > 1)
        assertTrue(frames.all { it.size <= 20 })
        assertEquals(4, frames.first().first().toInt())
        val packet = frames.flatMapIndexed { index, bytes -> bytes.drop(if (index == 0) 3 else 1) }.toByteArray()
        val encrypted = packet.copyOfRange(12, packet.size)
        val plain = Cipher.getInstance("AES/GCM/NoPadding").run {
            init(Cipher.DECRYPT_MODE, SecretKeySpec(secret, "AES"), GCMParameterSpec(128, packet.copyOfRange(0, 12)))
            doFinal(encrypted)
        }
        assertEquals(1L, ByteBuffer.wrap(plain).long)
        assertEquals(json, plain.copyOfRange(8, plain.size).toString(Charsets.UTF_8))
        assertTrue(disconnected.isEmpty())
    }

    @Test fun tabletReceivesBothStreamsOnOneSubscription() {
        server.quietState = { "quiet" }
        server.subscribed(address, true)
        server.mtu(address, 247)
        server.write(address, hello(peer))
        server.sent(address, true)
        server.write(address, byteArrayOf(3) + NotificationBleServer.proof(secret, "ipad"))
        server.sent(address, true)
        server.publish("notification")
        server.sent(address, true)
        server.sent(address, true)
        server.enabled = { false }
        server.sharingDisabled()
        server.quietChanged()
        assertEquals(listOf("quiet", "notification", "quiet"), messages.drop(2).map { frame ->
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(secret, "AES"), GCMParameterSpec(128, frame.copyOfRange(3, 15)))
            cipher.doFinal(frame.copyOfRange(15, frame.size)).drop(8).toByteArray().decodeToString()
        })
        assertTrue(disconnected.isEmpty())
    }

    @Test fun quietSubscriptionIsIndependentOfNotificationSharing() {
        var refreshes = 0
        server.onQuietMissing = { refreshes++ }
        server.quietState = { "state" }
        server.quietChanged()
        assertEquals(1, refreshes)
        server.quietState = { null }
        server.publish("private")
        server.subscribed(address, true)
        server.mtu(address, 247)
        server.write(address, hello(peer).also { it[0] = 7 })
        server.sent(address, true)
        server.write(address, byteArrayOf(3) + NotificationBleServer.proof(secret, "iphone"))
        server.sent(address, true)
        server.publish("private")
        server.quietState = { "state" }
        server.quietChanged()
        assertEquals(3, messages.size)
        server.sent(address, true)
        server.enabled = { false }
        server.publish("private")
        server.quietState = { """{"feature":"quiet-mode","kind":"state","on":false,"since":10}""" }
        server.quietChanged()
        assertEquals(4, messages.last().first().toInt())
        assertEquals(1, refreshes)
        server.quietState = { null }
        server.quietChanged()
        assertEquals(listOf(address), disconnected)
    }

    @Test fun unknownAndWrongProofGetNoNotification() {
        server.subscribed(address, true)
        server.write(address, hello(UUID.randomUUID()))
        assertEquals(listOf(address), disconnected)
        assertTrue(messages.isEmpty())
        server.forget(address)
        server.subscribed(address, true)
        server.write(address, hello(peer))
        server.sent(address, true)
        server.write(address, byteArrayOf(3) + ByteArray(16))
        assertEquals(2, disconnected.size)
        server.publish("test")
        assertEquals(1, messages.size)
    }
}
