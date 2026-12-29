package nexus.android.display

import android.media.MediaCodec
import android.media.MediaFormat
import android.media.MediaCodecInfo
import android.util.Log
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Surface
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketTimeoutException
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/** The pointer a Windows or Linux host sends apart from the picture, in the picture's pixels. */
class CursorFrame(
    val x: Int,
    val y: Int,
    val hotX: Int,
    val hotY: Int,
    val width: Int,
    val height: Int,
    /** ARGB, straight alpha, as `Bitmap.createBitmap` takes it. */
    val colors: IntArray,
    val generation: Int,
)

/**
 * The phone's side of a virtual display: the NXRD handshake, the picture, and the touches. The picture is HEVC,
 * decoded by MediaCodec straight into the screen's surface. Callbacks arrive on the main thread.
 */
class DisplayViewer(
    private val localId: UUID,
    private val remoteId: UUID,
    /** The core's key for one session with a trusted computer (`nexus_udp_key`). */
    private val key: (UUID, ByteArray) -> ByteArray?,
) {
    var onConnected: (() -> Unit)? = null
    var onDeclined: (() -> Unit)? = null
    var onStopped: (() -> Unit)? = null
    var onFps: ((Int) -> Unit)? = null
    /** The decoder put its first picture on the surface: what was there before (green on some phones) is gone. */
    var onPicture: (() -> Unit)? = null
    var onSize: ((Int, Int) -> Unit)? = null
    var onDecoderError: ((String) -> Unit)? = null

    /** The surface the picture goes to; null while the screen has none. */
    @Volatile var surface: Surface? = null

    @Volatile var frameWidth = 0
        private set
    @Volatile var frameHeight = 0
        private set

    private val main = Handler(Looper.getMainLooper())
    private val lock = Any()
    private val sender = Executors.newSingleThreadExecutor { Thread(it, "nexus-display-send") }
    private val frames = LinkedBlockingQueue<AssembledFrame>(8)
    private var socket: DatagramSocket? = null
    private var host: InetSocketAddress? = null
    @Volatile private var running = false
    @Volatile private var closed = false

    // Handshake and session, guarded by `lock`.
    private var helloNonce = ByteArray(0)
    private var helloPacket: DesktopPacket? = null
    private var sessionKey: ByteArray? = null
    private var session = 0L
    private val offered = LinkedHashMap<Long, ByteArray>()
    private var accepted = false
    private var lastHeard = 0L
    private var lastHello = 0L
    private var lastKeepalive = 0L
    private var sequence = 0L

    // Loss and keyframes.
    private val assembler = FrameAssembler()
    private var lossSince = 0L
    @Volatile private var keyframeAskedAt = 0L
    /** A frame was lost on the way: the decoder skips pictures until the next keyframe. */
    @Volatile private var afterLoss = false
    private var firstPicture = true
    /** Keyframes queued since the decoder was made. The first one comes out blank on some phones. */
    private var keyframesQueued = 0

    // Pointer.
    private var cursorX = 0
    private var cursorY = 0
    private var cursorVisible = true
    private var cursorShape: CursorFrame? = null
    private val cursorParts = HashMap<Long, Array<ByteArray?>>()

    /** Asks `host` for a monitor of `width` × `height` pixels and starts the threads. */
    @Synchronized
    fun open(hostName: String, port: Int, width: Int, height: Int, virtual: Boolean = true, network: android.net.Network? = null) {
        // Closed before it opened (the person pressed Cancel at once): nothing to start.
        if (closed) return
        val target = InetSocketAddress(InetAddress.getByName(hostName), port)
        val made = DatagramSocket(null as java.net.SocketAddress?)
        runCatching {
            made.reuseAddress = true
            made.receiveBufferSize = 8 shl 20
            made.soTimeout = 500
            network?.bindSocket(made)
            made.bind(InetSocketAddress(0))
        }.onFailure { made.close(); throw it }
        val nonce = Handshake.nonce()
        val hello = DesktopPacket(Nxrd.HELLO, if (virtual) Nxrd.FLAG_VIRTUAL_DISPLAY else 0, width = if (virtual) width else 0, height = if (virtual) height else 0, payload = Handshake.hello(localId, nonce))
        synchronized(lock) {
            helloNonce = nonce
            helloPacket = hello
            lastHello = now()
        }
        socket = made
        host = target
        running = true
        send(hello)
        Thread({ receiveLoop(made, target) }, "nexus-display-view").start()
        Thread(::decodeLoop, "nexus-display-decode").start()
    }

    /** Tells the host this viewer is gone, so it removes the monitor, and stops everything. */
    @Synchronized
    fun close() {
        closed = true
        if (!running) return
        running = false
        val current = synchronized(lock) { session }
        send(DesktopPacket(Nxrd.REJECT, session = current))
        val made = socket
        sender.execute { made?.close() }
        sender.shutdown()
        frames.clear()
    }

    fun move(x: Float, y: Float, viewWidth: Float, viewHeight: Float) {
        val (px, py) = DisplayPlan.framePosition(x, y, viewWidth, viewHeight, frameWidth, frameHeight)
        sendSealed(DesktopPacket(Nxrd.MOUSE_MOVE, frameId = nextSequence(), width = px, height = py))
    }

    fun button(button: Int, down: Boolean, x: Float, y: Float, viewWidth: Float, viewHeight: Float) {
        val (px, py) = DisplayPlan.framePosition(x, y, viewWidth, viewHeight, frameWidth, frameHeight)
        sendSealed(DesktopPacket(Nxrd.MOUSE_BUTTON, frameId = nextSequence(), width = px, height = py, payload = byteArrayOf(button.toByte(), if (down) 1 else 0)))
    }

    fun key(code: Int, down: Boolean, modifiers: Int = 0) {
        sendSealed(DesktopPacket(Nxrd.KEY, frameId = nextSequence(), payload = byteArrayOf(
            (code shr 8).toByte(), code.toByte(), if (down) 1 else 0, modifiers.toByte(),
        )))
    }

    fun scroll(delta: Short) {
        val value = delta.toInt()
        sendSealed(DesktopPacket(Nxrd.SCROLL, frameId = nextSequence(), payload = byteArrayOf((value shr 8).toByte(), value.toByte())))
    }

    /** The pointer to draw over the picture, or null while the host sends none (a Mac draws it into the picture). */
    fun cursor(): CursorFrame? = synchronized(lock) {
        val shape = cursorShape ?: return null
        if (!cursorVisible) return null
        CursorFrame(cursorX, cursorY, shape.hotX, shape.hotY, shape.width, shape.height, shape.colors, shape.generation)
    }

    private fun nextSequence(): Long = synchronized(lock) {
        sequence = (sequence + 1) and 0xFFFFFFFFL
        sequence
    }

    private fun send(packet: DesktopPacket) {
        val made = socket ?: return
        val target = host ?: return
        val bytes = packet.encode()
        runCatching { sender.execute { runCatching { made.send(DatagramPacket(bytes, bytes.size, target)) } } }
    }

    private fun sendSealed(packet: DesktopPacket) {
        val (key, current, live) = synchronized(lock) { Triple(sessionKey, session, accepted) }
        if (!live || key == null) return
        packet.session = current
        send(UdpSeal.protect(packet, key))
    }

    private fun receiveLoop(made: DatagramSocket, target: InetSocketAddress) {
        val buffer = ByteArray(2048)
        val datagram = DatagramPacket(buffer, buffer.size)
        while (running) {
            try {
                datagram.length = buffer.size
                made.receive(datagram)
                if (datagram.address == target.address && datagram.port == target.port) {
                    DesktopPacket.decode(buffer, datagram.length)?.let(::receive)
                }
            } catch (_: SocketTimeoutException) {
            } catch (_: Exception) {
                if (!running) break
            }
            if (running) tick()
        }
    }

    /** Until the host accepts, the hello goes again every second; then a sealed keepalive every 2 seconds. */
    private fun tick() {
        val time = now()
        var hello: DesktopPacket? = null
        var keepalive: DesktopPacket? = null
        synchronized(lock) {
            // Accepted but silent: the host may have moved to a key whose accept was lost. A new hello sorts it out.
            val lost = accepted && time - lastHeard >= 5000
            if ((!accepted || lost) && time - lastHello >= 1000) {
                hello = helloPacket
                lastHello = time
            }
            if (accepted && time - lastKeepalive >= 2000) {
                lastKeepalive = time
                keepalive = UdpSeal.protect(DesktopPacket(Nxrd.KEEPALIVE, session = session), sessionKey)
            }
        }
        hello?.let(::send)
        keepalive?.let(::send)
    }

    private fun receive(raw: DesktopPacket) {
        when (raw.kind) {
            Nxrd.CHALLENGE -> {
                answer(raw)
                return
            }
            Nxrd.ACCEPT -> {
                // Sealed with the key of the challenge this viewer answered, for that session.
                val key = synchronized(lock) { offered[raw.session] } ?: return
                UdpSeal.reveal(raw, key) ?: return
                val first = synchronized(lock) {
                    val first = !accepted
                    sessionKey = key
                    session = raw.session
                    accepted = true
                    lastKeepalive = now()
                    lastHeard = now()
                    first
                }
                requestKeyframe(force = true)
                if (first) main.post { onConnected?.invoke() }
                return
            }
        }
        val (key, current, live) = synchronized(lock) { Triple(sessionKey, session, accepted) }
        if (raw.kind == Nxrd.REJECT) {
            // An open reject: before a session any, after it only one for this session.
            if (live && raw.session != current) return
        } else if (raw.session != current) {
            return
        }
        val packet = UdpSeal.reveal(raw, key) ?: return
        if (!Nxrd.clear(packet.kind)) synchronized(lock) { lastHeard = now() }
        when (packet.kind) {
            Nxrd.REJECT -> {
                synchronized(lock) { accepted = false }
                main.post { if (live) onStopped?.invoke() else onDeclined?.invoke() }
            }
            Nxrd.VIDEO, Nxrd.PARITY, Nxrd.PARITY2 -> video(packet)
            Nxrd.CURSOR -> cursor(packet)
        }
    }

    /** The host answered the hello with its nonce. The sealed answer proves this phone holds the trusted key. */
    private fun answer(challenge: DesktopPacket) {
        if (challenge.payload.size != Nxrd.NONCE || challenge.session == 0L) return
        val (nonce, known) = synchronized(lock) { helloNonce to offered[challenge.session] }
        val sessionKey = known ?: key(remoteId, Handshake.context(nonce, challenge.payload)) ?: return
        if (sessionKey.size != 32) return
        synchronized(lock) {
            if (offered.size >= 16) offered.clear()
            offered[challenge.session] = sessionKey
        }
        send(UdpSeal.protect(DesktopPacket(Nxrd.ANSWER, session = challenge.session), sessionKey))
    }

    private fun video(packet: DesktopPacket) {
        val frame = assembler.ingest(packet)
        val time = now()
        if (assembler.lost) {
            afterLoss = true
            if (lossSince == 0L) lossSince = time
        }
        if (lossSince != 0L && time - lossSince >= 1000) {
            // Nothing arrived whole for a second: ask anyway, so the picture cannot stay frozen.
            lossSince = time
            requestKeyframe(force = false)
        }
        frame ?: return
        val oldWidth = frameWidth
        val oldHeight = frameHeight
        if (frame.width != 0) frameWidth = frame.width
        if (frame.height != 0) frameHeight = frame.height
        if (frameWidth != oldWidth || frameHeight != oldHeight) {
            val width = frameWidth
            val height = frameHeight
            main.post { onSize?.invoke(width, height) }
        }
        if (lossSince != 0L) {
            // The first whole frame after a loss: the network is back, so the keyframe now has a chance to arrive.
            lossSince = 0L
            if (!frame.isKeyframe) requestKeyframe(force = false)
        }
        if (!frames.offer(frame)) {
            // The decoder fell behind: start again from the next keyframe.
            frames.clear()
            requestKeyframe(force = true)
        }
    }

    /** The screen's surface changed size (the window turned): it is empty until a fresh picture comes. */
    fun refresh() {
        // Before the first picture there is nothing to redraw, and the host takes one request a second:
        // keep that one for the keyframe the decoder needs.
        if (codec == null) return
        requestKeyframe(force = true)
    }

    private fun requestKeyframe(force: Boolean) {
        val time = now()
        if (!force && time - keyframeAskedAt < 500) return
        keyframeAskedAt = time
        sendSealed(DesktopPacket(Nxrd.REQUEST_KEYFRAME))
    }

    private fun cursor(packet: DesktopPacket) {
        if (packet.flags and 2 != 0) {
            cursorShape(packet)
            return
        }
        if (packet.flags and 1 == 0 || packet.payload.size < 8) return
        synchronized(lock) {
            cursorX = get32(packet.payload, 0).toInt()
            cursorY = get32(packet.payload, 4).toInt()
            cursorVisible = packet.flags and 4 != 0
        }
    }

    private fun cursorShape(packet: DesktopPacket) {
        val count = packet.fragmentCount
        if (count <= 0 || packet.fragmentIndex >= count) return
        synchronized(lock) {
            var parts = cursorParts[packet.frameId]
            if (parts == null || parts.size != count) parts = arrayOfNulls(count)
            parts[packet.fragmentIndex] = packet.payload
            if (parts.any { it == null }) {
                cursorParts[packet.frameId] = parts
                return
            }
            cursorParts.clear()
            val bytes = parts.fold(ByteArray(0)) { all, part -> all + part!! }
            val width = packet.width
            val height = packet.height
            if (width <= 0 || height <= 0 || bytes.size != width * height * 4) return
            // BGRA bytes become ARGB colours.
            val colors = IntArray(width * height) { index ->
                val at = index * 4
                ((bytes[at + 3].toInt() and 0xFF) shl 24) or ((bytes[at + 2].toInt() and 0xFF) shl 16) or
                    ((bytes[at + 1].toInt() and 0xFF) shl 8) or (bytes[at].toInt() and 0xFF)
            }
            val hotX = (packet.timestamp shr 16).toInt().toShort().toInt()
            val hotY = packet.timestamp.toInt().toShort().toInt()
            cursorShape = CursorFrame(0, 0, hotX, hotY, width, height, colors, (cursorShape?.generation ?: 0) + 1)
        }
    }

    // MARK: Decoding

    @Volatile private var codec: MediaCodec? = null
    private var codecSurface: Surface? = null
    private var codecSets: List<ByteArray> = emptyList()
    /** After a loss or a new decoder, pictures wait for the next keyframe: no damaged picture is shown. */
    private var waitingForKeyframe = true
    private var shown = 0
    private var shownSince = 0L

    private fun decodeLoop() {
        val info = MediaCodec.BufferInfo()
        try {
            while (running) {
                followSurface()
                // Rotation can consume the first keyframe before a surface exists; a still desktop sends no pictures on its own.
                if (codecSurface?.isValid == true && (codec == null || waitingForKeyframe || firstPicture) && now() - keyframeAskedAt >= 1000) {
                    requestKeyframe(force = true)
                }
                val frame = frames.poll(4, TimeUnit.MILLISECONDS)
                if (frame != null) feed(frame)
                drain(info)
            }
        } finally {
            release()
        }
    }

    /** The surface came, went, or changed while the screen turned: the decoder follows it. */
    private fun followSurface() {
        val target = surface
        if (target === codecSurface) return
        firstPicture = true
        keyframesQueued = 0
        val current = codec
        if (current != null && target != null && Build.VERSION.SDK_INT >= 23) {
            if (runCatching { current.setOutputSurface(target) }.isSuccess) {
                codecSurface = target
                waitingForKeyframe = true
                // The new surface is empty, and a still screen sends nothing: without a fresh picture it stays
                // black (the window turns to landscape right after the first frames) until the pointer moves.
                requestKeyframe(force = true)
                return
            }
        }
        release()
        codecSurface = target
        if (target != null) requestKeyframe(force = true)
    }

    private fun feed(frame: AssembledFrame) {
        val unit = Hevc.unit(frame.payload)
        if (unit == null) {
            requestKeyframe(force = false)
            return
        }
        if (afterLoss) {
            afterLoss = false
            waitingForKeyframe = true
        }
        val target = codecSurface?.takeIf { it.isValid } ?: return
        if (waitingForKeyframe && !unit.irap) {
            requestKeyframe(force = false)
            return
        }
        if (unit.parameterSets.isNotEmpty() && (codec == null || !sameSets(unit.parameterSets, codecSets))) {
            release()
            configure(unit.parameterSets, frame.width, frame.height, target)
        }
        val decoder = codec
        if (decoder == null) {
            waitingForKeyframe = true
            requestKeyframe(force = false)
            return
        }
        try {
            val index = decoder.dequeueInputBuffer(20_000)
            if (index < 0) {
                waitingForKeyframe = true
                requestKeyframe(force = false)
                return
            }
            val buffer = decoder.getInputBuffer(index) ?: return
            buffer.clear()
            if (buffer.capacity() < unit.annexB.size) {
                decoder.queueInputBuffer(index, 0, 0, 0, 0)
                waitingForKeyframe = true
                requestKeyframe(force = true)
                return
            }
            buffer.put(unit.annexB)
            val flags = if (unit.irap) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
            decoder.queueInputBuffer(index, 0, unit.annexB.size, SystemClock.elapsedRealtimeNanos() / 1000, flags)
            if (unit.irap) {
                keyframesQueued++
                // A Snapdragon 720G decodes the first keyframe after start as an empty (green) picture, and every
                // later frame only paints what changed over it. A second keyframe puts the whole picture back.
                if (keyframesQueued == 1) requestKeyframe(force = true)
            }
            if (unit.irap) waitingForKeyframe = false
        } catch (_: Exception) {
            release()
            requestKeyframe(force = true)
        }
    }

    private fun drain(info: MediaCodec.BufferInfo) {
        val decoder = codec ?: return
        try {
            while (true) {
                val index = decoder.dequeueOutputBuffer(info, 0)
                when {
                    index >= 0 -> {
                        // Shown as soon as it is decoded: the picture is live, there is nothing to pace.
                        decoder.releaseOutputBuffer(index, true)
                        if (firstPicture && keyframesQueued >= 2) {
                            // The surface shows a real picture only from now: until then the screen covers it.
                            firstPicture = false
                            main.post { onPicture?.invoke() }
                        }
                        countShown()
                    }
                    index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> continue
                    else -> return
                }
            }
        } catch (_: Exception) {
            release()
            requestKeyframe(force = true)
        }
    }

    private fun configure(sets: List<ByteArray>, width: Int, height: Int, target: Surface) {
        val w = width.coerceAtLeast(640)
        val h = height.coerceAtLeast(480)
        val candidates = DisplayDecoders.available().filter { DisplayDecoders.supports(it, w, h) }
        for (candidate in candidates) {
            // Some vendor decoders reject low-latency or operating-rate hints even when the frame size is supported.
            if (DisplayDecoders.hardware(candidate) && startDecoder(candidate, sets, w, h, target, optimized = true)) return
            if (startDecoder(candidate, sets, w, h, target, optimized = false)) return
        }
        Log.w("NexusDisplay", "No HEVC decoder could start for ${w}x$h")
        main.post { onDecoderError?.invoke("This device could not decode the shared screen.") }
    }

    private fun startDecoder(info: MediaCodecInfo, sets: List<ByteArray>, width: Int, height: Int, target: Surface, optimized: Boolean): Boolean {
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_HEVC, width, height)
        format.setByteBuffer("csd-0", java.nio.ByteBuffer.wrap(Hevc.codecData(sets)))
        format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 4 shl 20)
        if (optimized) {
            val rate = DisplayDecoders.maxRate(info, width, height)
            format.setInteger(MediaFormat.KEY_FRAME_RATE, minOf(60, rate))
            format.setInteger(MediaFormat.KEY_OPERATING_RATE, rate)
            format.setInteger(MediaFormat.KEY_PRIORITY, 0)
            if (Build.VERSION.SDK_INT >= 30) format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
            // Each vendor reads its own no-reordering hint and leaves the others alone.
            format.setInteger("vendor.qti-ext-dec-picture-order.enable", 1)
            format.setInteger("vendor.qti-ext-dec-low-latency.enable", 1)
            format.setInteger("vdec-lowlatency", 1)
            format.setInteger("vendor.rtc-ext-dec-low-latency.enable", 1)
            format.setInteger("vendor.hisi-ext-low-latency-video-dec.video-scene-for-low-latency-req", 1)
            format.setInteger("vendor.low-latency.enable", 1)
        }
        var made: MediaCodec? = null
        try {
            made = MediaCodec.createByCodecName(info.name)
            made.configure(format, target, null, 0)
            made.start()
        } catch (error: Exception) {
            Log.w("NexusDisplay", "${info.name} failed at ${width}x$height (optimized=$optimized)", error)
            runCatching { made?.release() }
            return false
        }
        Log.i("NexusDisplay", "Using ${info.name} for ${width}x$height (optimized=$optimized)")
        codec = made
        codecSets = sets
        firstPicture = true
        keyframesQueued = 0
        waitingForKeyframe = true
        return true
    }

    private fun release() {
        val current = codec ?: return
        codec = null
        codecSets = emptyList()
        waitingForKeyframe = true
        runCatching { current.stop() }
        runCatching { current.release() }
    }

    private fun countShown() {
        val time = now()
        if (shownSince == 0L) shownSince = time
        shown++
        val elapsed = time - shownSince
        if (elapsed >= 1000) {
            val fps = Math.round(shown * 1000.0 / elapsed).toInt()
            shown = 0
            shownSince = time
            main.post { onFps?.invoke(fps) }
        }
    }

    private fun sameSets(left: List<ByteArray>, right: List<ByteArray>): Boolean =
        left.size == right.size && left.indices.all { left[it].contentEquals(right[it]) }

    private fun now(): Long = SystemClock.elapsedRealtime()
}
