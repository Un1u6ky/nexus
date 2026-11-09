package nexus.android.sound

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import java.util.ArrayDeque

/** How much sound waits before playing starts, and when old sound is dropped so the delay does not grow. */
class JitterBuffer(private val bytesPerMs: Double, private val startAfterMs: Double = 120.0, private val dropAboveMs: Double = 450.0) {
    private val blocks = ArrayDeque<ByteArray>()
    private var queued = 0
    var started = false
        private set

    val queuedMs: Double get() = queued / bytesPerMs

    @Synchronized
    fun add(bytes: ByteArray) {
        blocks.addLast(bytes)
        queued += bytes.size
        // The network stalled and the sound piled up: keep the newest part instead of lagging behind.
        while (queuedMs > dropAboveMs && blocks.size > 1) {
            queued -= blocks.removeFirst().size
            started = false
        }
    }

    /** The next block to play, or null while the buffer is still filling. */
    @Synchronized
    fun take(): ByteArray? {
        if (!started && queuedMs < startAfterMs) return null
        started = true
        val next = blocks.pollFirst() ?: run {
            started = false
            return null
        }
        queued -= next.size
        return next
    }

    @Synchronized
    fun clear() {
        blocks.clear()
        queued = 0
        started = false
    }
}

/** Plays the sound a computer streams to this phone, on the speaker, headphones, or Bluetooth. */
class ComputerSoundPlayer {
    @Volatile var playing = false
        private set
    private var track: AudioTrack? = null
    private var buffer: JitterBuffer? = null
    private var thread: Thread? = null
    private val lock = Object()

    fun open(sampleRate: Int, channels: Int): Boolean {
        stop()
        val rate = if (sampleRate == 44_100) 44_100 else 48_000
        val stereo = channels >= 2
        val mask = if (stereo) AudioFormat.CHANNEL_OUT_STEREO else AudioFormat.CHANNEL_OUT_MONO
        val frame = if (stereo) 4 else 2
        val minimum = AudioTrack.getMinBufferSize(rate, mask, AudioFormat.ENCODING_PCM_16BIT)
        val made = runCatching {
            AudioTrack.Builder()
                .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
                .setAudioFormat(AudioFormat.Builder().setSampleRate(rate).setChannelMask(mask).setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
                .setBufferSizeInBytes(maxOf(minimum, rate * frame / 5))
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
        }.getOrNull() ?: return false
        val jitter = JitterBuffer(rate * frame / 1000.0)
        track = made
        buffer = jitter
        playing = true
        made.play()
        thread = Thread({ pump(made, jitter) }, "nexus-sound").apply { start() }
        return true
    }

    /** One block of PCM from the core's thread. */
    fun push(bytes: ByteArray) {
        val jitter = buffer ?: return
        jitter.add(bytes)
        synchronized(lock) { lock.notifyAll() }
    }

    private fun pump(track: AudioTrack, jitter: JitterBuffer) {
        while (playing && this.track === track) {
            val block = jitter.take()
            if (block == null) {
                synchronized(lock) { lock.wait(10) }
                continue
            }
            track.write(block, 0, block.size)
        }
    }

    fun stop() {
        playing = false
        synchronized(lock) { lock.notifyAll() }
        thread?.join(200)
        thread = null
        track?.let { runCatching { it.stop() }; it.release() }
        track = null
        buffer?.clear()
        buffer = null
    }
}
