package nexus.android.audio

import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder

class AudioCapture(
    private val send: (timestampUs: Long, bytes: ByteArray) -> Unit,
    private val ready: () -> Unit,
    private val failed: (String) -> Unit,
) {
    @Volatile private var running = false
    private var thread: Thread? = null
    private var record: AudioRecord? = null

    fun start() {
        if (running) return
        running = true
        val thread = Thread {
            try {
                val min = AudioRecord.getMinBufferSize(48_000, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
                val recorder = AudioRecord.Builder()
                    .setAudioSource(MediaRecorder.AudioSource.MIC)
                    .setAudioFormat(
                        AudioFormat.Builder()
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .setSampleRate(48_000)
                            .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                            .build(),
                    )
                    .setBufferSizeInBytes(maxOf(min, 960 * 2 * 4))
                    .build()
                record = recorder
                if (recorder.state != AudioRecord.STATE_INITIALIZED) {
                    failed("The microphone could not start.")
                    running = false
                    return@Thread
                }
                recorder.startRecording()
                ready()
                val block = ByteArray(960 * 2)
                var timestamp = 0L
                while (running) {
                    var filled = 0
                    while (running && filled < block.size) {
                        val read = recorder.read(block, filled, block.size - filled)
                        if (read <= 0) break
                        filled += read
                    }
                    if (filled == block.size) {
                        send(timestamp, block.copyOf())
                        timestamp += 20_000
                    }
                }
                recorder.stop()
                recorder.release()
            } catch (error: Exception) {
                failed(error.message ?: "The microphone could not start.")
            }
        }
        this.thread = thread
        thread.start()
    }

    fun stop() {
        running = false
        thread?.join(1000)
        thread = null
        record = null
    }
}
