package nexus.android.display

import android.net.Network
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketTimeoutException
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/** A computer that offers itself as a display: it pressed Add Display and answered the probe. */
data class DisplayPeer(val id: UUID, val name: String, val host: String, val virtual: Boolean = true)

/** A trusted computer that is online, with the addresses the file session knows (comma-separated). */
data class DisplayComputer(val id: UUID, val name: String, val hosts: String, val network: Network? = null)

/**
 * The phone as one more monitor of a Mac, Windows, or Linux computer. The computer presses Add Display, the phone
 * finds it by asking each trusted computer at its file-session address (no mDNS, so a mesh network works too), and
 * Use as Display fills the phone's screen, in landscape, with the computer's new monitor. Main thread only.
 */
class PhoneDisplay {
    /** The core's key for one screen session with a trusted computer. */
    var key: (UUID, ByteArray) -> ByteArray? = { _, _ -> null }
    /** This phone's rotating id, announced instead of its device id. */
    var presence: () -> UUID? = { null }
    /** Turns a rotating id from an answer into the trusted computer's id. */
    var resolve: (UUID) -> UUID = { it }

    var peers by mutableStateOf(listOf<DisplayPeer>())
        private set
    /** The computer whose monitor fills the screen, or is being asked for. */
    var showing by mutableStateOf<DisplayPeer?>(null)
        private set
    var viewer by mutableStateOf<DisplayViewer?>(null)
        private set
    var connected by mutableStateOf(false)
        private set
    var framesPerSecond by mutableIntStateOf(0)
        private set
    /** True once the decoder drew a real picture; the screen stays black until then. */
    var pictureShown by mutableStateOf(false)
        private set
    var frameSize by mutableStateOf(0 to 0)
        private set
    /** English, drawn through L: "Waiting…" carries the computer's name in `statusName`. */
    var status by mutableStateOf("")
        private set
    var statusName by mutableStateOf("")
        private set

    private val main = Handler(Looper.getMainLooper())
    private var computers = listOf<DisplayComputer>()
    private val answers = ConcurrentHashMap<UUID, Pair<DisplayPeer, Long>>()
    private var expected = mapOf<Pair<Network?, String>, UUID>()
    private var looking = 0
    private val probeSockets = mutableMapOf<Network?, DatagramSocket>()
    private val probeSender = Executors.newSingleThreadExecutor { Thread(it, "nexus-display-probe-send") }
    private val tick = object : Runnable {
        override fun run() {
            sendProbe()
            main.postDelayed(this, 3000)
        }
    }

    fun setComputers(list: List<DisplayComputer>) {
        if (computers == list) return
        answers.keys.removeIf { id ->
            val old = computers.firstOrNull { it.id == id }
            val next = list.firstOrNull { it.id == id }
            next == null || old?.network != next.network || old?.hosts != next.hosts
        }
        computers = list
        if (looking > 0) sendProbe()
        publish()
    }

    /** The page with the list is on screen: ask the computers every 3 seconds. */
    fun startLooking() {
        looking++
        if (looking == 1) {
            main.removeCallbacks(tick)
            main.post(tick)
        }
    }

    fun stopLooking() {
        looking = (looking - 1).coerceAtLeast(0)
        if (looking == 0) {
            main.removeCallbacks(tick)
            val sockets = probeSockets.values.toList()
            probeSockets.clear()
            probeSender.execute { sockets.forEach { it.close() } }
        }
    }

    /** Asks the computer for a monitor of `width` × `height` pixels (this screen in landscape). */
    fun use(peer: DisplayPeer, width: Int, height: Int) {
        if (peer !in peers) return
        val computer = computers.firstOrNull { it.id == peer.id } ?: return
        disconnect()
        val made = DisplayViewer(presence() ?: UUID.randomUUID(), peer.id, key)
        made.onConnected = {
            if (viewer === made) {
                connected = true
                status = "Connected."
            }
        }
        made.onDeclined = { if (viewer === made) close(if (peer.virtual) "The computer declined the display." else "The computer declined screen sharing.") }
        made.onStopped = { if (viewer === made) close(if (peer.virtual) "The computer removed the display." else "The computer stopped sharing its screen.") }
        made.onFps = { if (viewer === made) framesPerSecond = it }
        made.onPicture = { if (viewer === made) { pictureShown = true; status = "Connected." } }
        made.onDecoderError = { if (viewer === made) status = it }
        made.onSize = { width, height -> if (viewer === made) frameSize = width to height }
        // Querying decoder capabilities, resolving the address and binding a socket stay off the main thread.
        probeSender.execute {
            val (w, h) = if (peer.virtual) DisplayDecoders.virtualSize(width, height) else DisplayPlan.size(width, height)
            val opened = runCatching { made.open(peer.host, Nxrd.PORT, w, h, peer.virtual, computer.network) }.isSuccess
            main.post {
                if (!opened && viewer === made) close("Nexus could not open the display connection.")
            }
        }
        viewer = made
        connected = false
        pictureShown = false
        frameSize = 0 to 0
        framesPerSecond = 0
        status = if (peer.virtual) "Waiting for %@ to allow the display…" else "Waiting for %@ to allow screen sharing…"
        statusName = peer.name
        showing = peer
    }

    /** Ends the session: the computer hears a reject and removes the monitor. */
    fun disconnect() {
        close("")
    }

    private fun close(reason: String) {
        val current = viewer
        viewer = null
        current?.close()
        showing = null
        connected = false
        pictureShown = false
        frameSize = 0 to 0
        framesPerSecond = 0
        status = reason
        statusName = ""
    }

    private fun sendProbe() {
        val targets = DisplayPlan.targets(computers.map { it.id to it.hosts })
        val networks = computers.associate { it.id to it.network }
        val groups = targets.groupBy { (id, _) -> networks[id] }
        expected = targets.associate { (id, host) -> (networks[id] to host) to id }
        for (unused in probeSockets.keys - groups.keys) {
            val socket = probeSockets.remove(unused)
            probeSender.execute { socket?.close() }
        }
        val id = presence() ?: return
        val payload = DesktopPacket(Nxrd.PROBE, payload = Handshake.probe(id)).encode()
        for ((network, group) in groups) {
            val socket = probeSockets[network] ?: openProbe(network) ?: continue
            probeSender.execute {
                for ((_, host) in group) {
                    runCatching { socket.send(DatagramPacket(payload, payload.size, InetSocketAddress(InetAddress.getByName(host), Nxrd.PORT))) }
                }
            }
        }
        publish()
    }

    private fun openProbe(network: Network?): DatagramSocket? {
        val socket = runCatching { DatagramSocket(null as java.net.SocketAddress?) }.getOrNull() ?: return null
        runCatching {
            socket.reuseAddress = true
            socket.soTimeout = 1000
            network?.bindSocket(socket)
            socket.bind(InetSocketAddress(0))
        }.onFailure { socket.close(); return null }
        probeSockets[network] = socket
        Thread({
            val buffer = ByteArray(2048)
            val datagram = DatagramPacket(buffer, buffer.size)
            while (!socket.isClosed) {
                try {
                    datagram.length = buffer.size
                    socket.receive(datagram)
                    val packet = DesktopPacket.decode(buffer, datagram.length) ?: continue
                    if (packet.kind != Nxrd.PRESENT) continue
                    val (seen, mode) = Handshake.present(packet.payload) ?: continue
                    val host = datagram.address.hostAddress ?: continue
                    main.post { if (probeSockets[network] === socket) answered(resolve(seen), host, mode, network) }
                } catch (_: SocketTimeoutException) {
                } catch (_: Exception) {
                    break
                }
            }
        }, "nexus-display-probe").start()
        return socket
    }

    private fun answered(id: UUID, host: String, mode: String, network: Network?) {
        // Only the computer that was asked at this address may answer for it.
        if (expected[network to host] != id) return
        val computer = computers.firstOrNull { it.id == id } ?: return
        if (mode == "display" || mode.isEmpty()) {
            answers[id] = DisplayPeer(id, computer.name, host, virtual = mode == "display") to SystemClock.elapsedRealtime()
        } else answers.remove(id)
        publish()
    }

    private fun publish() {
        val now = SystemClock.elapsedRealtime()
        answers.entries.removeIf { now - it.value.second > LIFETIME_MILLIS }
        val next = computers.mapNotNull { computer ->
            answers[computer.id]?.first?.copy(name = computer.name)
        }.sortedBy { it.name.lowercase() }
        if (next != peers) peers = next
    }

    private companion object {
        /** An answer older than this no longer lists the computer. */
        const val LIFETIME_MILLIS = 10_000L
    }
}
