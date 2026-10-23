package nexus.android.find

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import kotlin.math.min

// TODO: the find-device sound still does not play on the phone.
class FindTone(private val context: Context) {
    @Volatile private var playing = false
    @Volatile private var generation = 0
    @Volatile private var track: AudioTrack? = null
    private var worker: Thread? = null

    fun play(): Boolean {
        stop()
        val token = ++generation
        playing = true
        val thread = Thread {
            val attributes = AudioAttributes.Builder()
                .setLegacyStreamType(AudioManager.STREAM_ALARM)
                .build()
            val format = AudioFormat.Builder()
                .setSampleRate(FindSamples.rate)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                .build()
            val minBytes = AudioTrack.getMinBufferSize(
                FindSamples.rate,
                AudioFormat.CHANNEL_OUT_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            val current = try {
                AudioTrack.Builder()
                    .setAudioAttributes(attributes)
                    .setAudioFormat(format)
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .setBufferSizeInBytes(maxOf(minBytes, FindSamples.rate * 2))
                    .build()
            } catch (_: Exception) {
                if (generation == token) playing = false
                return@Thread
            }
            if (generation != token || current.state != AudioTrack.STATE_INITIALIZED) {
                current.release()
                if (generation == token) playing = false
                return@Thread
            }
            track = current
            focus(attributes)
            current.play()
            val chunkFrames = 2048
            val chunk = ByteArray(chunkFrames * 2)
            var index = 0
            try {
                while (playing && generation == token && index < FindSamples.count) {
                    val frames = min(chunkFrames, FindSamples.count - index)
                    FindSamples.write(chunk, index, frames)
                    var wrote = 0
                    val bytes = frames * 2
                    while (playing && generation == token && wrote < bytes) {
                        val count = current.write(chunk, wrote, bytes - wrote, AudioTrack.WRITE_BLOCKING)
                        if (count < 0) break
                        wrote += count
                    }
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
    }

    fun isPlaying(): Boolean = playing

    private fun focus(attributes: AudioAttributes) {
        val manager = context.getSystemService(AudioManager::class.java) ?: return
        if (Build.VERSION.SDK_INT >= 26) {
            val request = android.media.AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(attributes)
                .build()
            manager.requestAudioFocus(request)
        }
    }
}
