package nexus.android.find

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.PowerManager
import kotlin.math.min

class FindTone(private val context: Context) {
    @Volatile private var playing = false
    @Volatile private var generation = 0
    @Volatile private var track: AudioTrack? = null
    private var worker: Thread? = null
    private var wake: Pair<PowerManager.WakeLock, Int>? = null

    fun play(): Boolean {
        stop()
        val token = ++generation
        playing = true
        holdWake(token)
        val thread = Thread {
            val attributes = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ALARM)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
            focusGranted(attributes)
            val sampleRate = outputRate()
            val current = openTrack(attributes, sampleRate) ?: openTrack(attributes, FindSamples.rate)
            if (current == null || generation != token) {
                current?.release()
                if (generation == token) playing = false
                dropWake(token)
                return@Thread
            }
            val rate = current.sampleRate.takeIf { it > 0 } ?: sampleRate
            val total = rate * FindSamples.seconds
            track = current
            current.play()
            val chunkFrames = 2048
            val chunk = ByteArray(chunkFrames * 2)
            var index = 0
            try {
                while (playing && generation == token && index < total) {
                    val frames = min(chunkFrames, total - index)
                    FindSamples.write(chunk, index, frames, rate)
                    var wrote = 0
                    val bytes = frames * 2
                    var failed = false
                    while (playing && generation == token && wrote < bytes) {
                        val count = current.write(chunk, wrote, bytes - wrote, AudioTrack.WRITE_BLOCKING)
                        if (count < 0) {
                            failed = true
                            break
                        }
                        wrote += count
                    }
                    if (failed) break
                    index += frames
                }
                var spins = 0
                while (playing && generation == token && current.playState == AudioTrack.PLAYSTATE_PLAYING && current.playbackHeadPosition < index && spins < 500) {
                    Thread.sleep(40)
                    spins++
                }
            } catch (_: Exception) {
            } finally {
                if (track === current) track = null
                runCatching { current.pause() }
                runCatching { current.flush() }
                runCatching { current.release() }
                if (generation == token) playing = false
                dropWake(token)
            }
        }
        worker = thread
        thread.start()
        return true
    }

    fun stop() {
        generation++
        playing = false
        val current = track
        runCatching { current?.pause() }
        runCatching { current?.flush() }
        worker?.join(500)
        worker = null
        dropWake(null)
    }

    fun isPlaying(): Boolean = playing

    private fun focusGranted(attributes: AudioAttributes) {
        val manager = context.getSystemService(AudioManager::class.java) ?: return
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
            .setAudioAttributes(attributes)
            .build()
        manager.requestAudioFocus(request)
    }

    private fun outputRate(): Int {
        val reported = context.getSystemService(AudioManager::class.java)
            ?.getProperty(AudioManager.PROPERTY_OUTPUT_SAMPLE_RATE)
            ?.toIntOrNull()
        return if (reported != null && reported in 8_000..192_000) reported else FindSamples.rate
    }

    private fun openTrack(attributes: AudioAttributes, sampleRate: Int): AudioTrack? {
        val minBytes = AudioTrack.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_OUT_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        if (minBytes <= 0) return null
        val format = AudioFormat.Builder()
            .setSampleRate(sampleRate)
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
            .build()
        val track = try {
            AudioTrack.Builder()
                .setAudioAttributes(attributes)
                .setAudioFormat(format)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .setBufferSizeInBytes(maxOf(minBytes, sampleRate * 2))
                .build()
        } catch (_: Exception) {
            return null
        }
        if (track.state != AudioTrack.STATE_INITIALIZED) {
            track.release()
            return null
        }
        return track
    }

    private fun holdWake(token: Int) {
        val power = context.getSystemService(PowerManager::class.java) ?: return
        val lock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "nexus:find")
        lock.setReferenceCounted(false)
        lock.acquire(25_000L)
        val previous = synchronized(this) {
            val old = wake?.first
            wake = lock to token
            old
        }
        if (previous?.isHeld == true) runCatching { previous.release() }
    }

    private fun dropWake(token: Int?) {
        val lock = synchronized(this) {
            val current = wake ?: return
            if (token != null && current.second != token) return
            wake = null
            current.first
        }
        if (lock.isHeld) runCatching { lock.release() }
    }
}
