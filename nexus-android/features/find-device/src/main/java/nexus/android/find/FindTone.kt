package nexus.android.find

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import kotlin.math.PI
import kotlin.math.sin

class FindTone {
    @Volatile private var playing = false
    private var thread: Thread? = null

    fun play(): Boolean {
        stop()
        playing = true
        val worker = Thread {
            val rate = 48_000
            val block = ShortArray(rate / 10)
            val track = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build(),
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(rate)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build(),
                )
                .setBufferSizeInBytes(block.size * 2)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
            try {
                track.play()
                var sample = 0
                val total = rate * 20
                while (playing && sample < total) {
                    val frequency = if ((sample / rate) % 2 == 0) 880.0 else 660.0
                    for (index in block.indices) {
                        val time = (sample + index).toDouble() / rate
                        block[index] = (sin(2 * PI * frequency * time) * 8000).toInt().toShort()
                    }
                    track.write(block, 0, block.size)
                    sample += block.size
                }
            } catch (_: Exception) {
            } finally {
                playing = false
                runCatching { track.stop() }
                track.release()
            }
        }
        thread = worker
        worker.start()
        return true
    }

    fun stop() {
        playing = false
        thread?.join(500)
        thread = null
    }

    fun isPlaying(): Boolean = playing
}
