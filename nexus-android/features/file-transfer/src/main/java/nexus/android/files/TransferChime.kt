package nexus.android.files

import android.app.NotificationManager
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.MediaPlayer
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.io.File

object TransferChime {
    private val last = HashMap<TransferCue.Kind, Long>()
    private val main = Handler(Looper.getMainLooper())
    private val playing = ArrayList<MediaPlayer>()
    private var app: Context? = null

    fun bind(context: Context) {
        app = context.applicationContext
    }

    fun sending() = play(TransferCue.Kind.Sending)
    fun sent() = play(TransferCue.Kind.Sent)
    fun receiving() = play(TransferCue.Kind.Receiving)
    fun received() = play(TransferCue.Kind.Received)

    private fun play(kind: TransferCue.Kind) {
        val now = SystemClock.elapsedRealtime()
        synchronized(last) {
            if (!TransferCue.accepts(last[kind], now)) return
            last[kind] = now
        }
        val wav = TransferCue.wav(kind)
        main.post { start(kind, wav) }
    }

    private fun start(kind: TransferCue.Kind, wav: ByteArray) {
        if (!notificationsAllowed()) return
        val context = app ?: return
        val attributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_NOTIFICATION)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()
        focusGranted(attributes)
        val file = File(context.cacheDir, "nexus-${kind.name}.wav")
        try {
            file.writeBytes(wav)
            val player = MediaPlayer()
            player.setAudioAttributes(attributes)
            player.setDataSource(file.absolutePath)
            player.setOnCompletionListener { done ->
                playing.remove(done)
                done.release()
            }
            player.setOnErrorListener { done, _, _ ->
                playing.remove(done)
                done.release()
                true
            }
            player.prepare()
            player.setVolume(1f, 1f)
            playing.add(player)
            player.start()
        } catch (_: Exception) {
            stream(attributes, kind)
        }
    }

    private fun stream(attributes: AudioAttributes, kind: TransferCue.Kind) {
        val native = outputRate()
        val pcm = TransferCue.pcm(kind, native)
        val format = AudioFormat.Builder()
            .setSampleRate(native)
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
            .build()
        val min = AudioTrack.getMinBufferSize(native, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val track = try {
            AudioTrack.Builder()
                .setAudioAttributes(attributes)
                .setAudioFormat(format)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .setBufferSizeInBytes(maxOf(pcm.size, min))
                .build()
        } catch (_: Exception) {
            return
        }
        if (track.state != AudioTrack.STATE_INITIALIZED) {
            track.release()
            return
        }
        track.play()
        val written = track.write(pcm, 0, pcm.size)
        if (written <= 0) {
            track.release()
            return
        }
        val ms = written / 2 * 1000L / native + 400
        main.postDelayed({
            runCatching { track.stop() }
            track.release()
        }, ms)
    }

    private fun outputRate(): Int {
        val reported = app?.getSystemService(AudioManager::class.java)
            ?.getProperty(AudioManager.PROPERTY_OUTPUT_SAMPLE_RATE)
            ?.toIntOrNull()
        return if (reported != null && reported in 8_000..192_000) reported else TransferCue.rate
    }

    private fun notificationsAllowed(): Boolean {
        val context = app ?: return false
        val notifications = context.getSystemService(NotificationManager::class.java) ?: return false
        if (!notifications.areNotificationsEnabled()) return false
        return when (notifications.currentInterruptionFilter) {
            NotificationManager.INTERRUPTION_FILTER_NONE,
            NotificationManager.INTERRUPTION_FILTER_ALARMS -> false
            else -> true
        }
    }

    private fun focusGranted(attributes: AudioAttributes) {
        val manager = app?.getSystemService(AudioManager::class.java) ?: return
        if (Build.VERSION.SDK_INT < 26) return
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
            .setAudioAttributes(attributes)
            .build()
        manager.requestAudioFocus(request)
    }
}
