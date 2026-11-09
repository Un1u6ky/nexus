package nexus.android.sound

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import androidx.annotation.RequiresApi

/**
 * Sends what this phone plays to a computer: the sound of apps that allow it (most music and video apps), not
 * calls and not the microphone. Android asks the person first, and the status bar shows it while it runs.
 */
@RequiresApi(29)
class PhoneSoundShare(private val context: Context) {
    companion object {
        const val RATE = 48_000
        const val CHANNELS = 2
        /** 20 ms of stereo PCM16. */
        const val BLOCK = RATE / 50 * CHANNELS * 2

        val supported: Boolean get() = Build.VERSION.SDK_INT >= 29

        fun consent(context: Context): Intent =
            context.getSystemService(MediaProjectionManager::class.java).createScreenCaptureIntent()
    }

    @Volatile var running = false
        private set
    private var projection: MediaProjection? = null
    private var record: AudioRecord? = null
    private var thread: Thread? = null
    /** Called with the time and the PCM of each block, off the main thread. */
    var send: ((Long, ByteArray) -> Unit)? = null
    var ended: ((String?) -> Unit)? = null

    /** The consent result from the system dialog. The foreground service must run before this. */
    @SuppressLint("MissingPermission")
    fun start(resultCode: Int, data: Intent): Boolean {
        stop()
        if (context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != android.content.pm.PackageManager.PERMISSION_GRANTED) return false
        val manager = context.getSystemService(MediaProjectionManager::class.java)
        val made = runCatching { manager.getMediaProjection(resultCode, data) }.getOrNull() ?: return false
        made.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                if (running) {
                    stop()
                    ended?.invoke(null)
                }
            }
        }, android.os.Handler(android.os.Looper.getMainLooper()))
        val config = AudioPlaybackCaptureConfiguration.Builder(made)
            .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
            .addMatchingUsage(AudioAttributes.USAGE_GAME)
            .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
            .build()
        val format = AudioFormat.Builder().setSampleRate(RATE).setChannelMask(AudioFormat.CHANNEL_IN_STEREO).setEncoding(AudioFormat.ENCODING_PCM_16BIT).build()
        val minimum = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_STEREO, AudioFormat.ENCODING_PCM_16BIT)
        val recorder = runCatching {
            AudioRecord.Builder().setAudioFormat(format).setBufferSizeInBytes(maxOf(minimum, BLOCK * 8)).setAudioPlaybackCaptureConfig(config).build()
        }.getOrNull()
        if (recorder == null || recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder?.release()
            made.stop()
            return false
        }
        projection = made
        record = recorder
        running = true
        recorder.startRecording()
        thread = Thread({ pump(recorder) }, "nexus-phone-sound").apply { start() }
        return true
    }

    private fun pump(recorder: AudioRecord) {
        val started = System.nanoTime()
        var frames = 0L
        while (running && record === recorder) {
            val block = ByteArray(BLOCK)
            val read = recorder.read(block, 0, block.size)
            if (read <= 0) {
                if (read < 0) break
                continue
            }
            val time = started / 1000 + frames * 1_000_000 / RATE
            frames += read / (CHANNELS * 2)
            send?.invoke(time, if (read == block.size) block else block.copyOf(read))
        }
    }

    fun stop() {
        running = false
        thread?.join(200)
        thread = null
        record?.let { runCatching { it.stop() }; it.release() }
        record = null
        projection?.let { runCatching { it.stop() } }
        projection = null
    }
}
