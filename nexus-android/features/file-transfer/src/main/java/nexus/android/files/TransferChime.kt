package nexus.android.files

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock

// TODO: file transfer chimes still do not play on the phone.
object TransferChime {
    private val last = HashMap<TransferCue.Kind, Long>()
    private val main = Handler(Looper.getMainLooper())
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
        val pcm = TransferCue.pcm(kind)
        main.post { start(pcm) }
    }

    private fun start(pcm: ByteArray) {
        val attributes = AudioAttributes.Builder()
            .setLegacyStreamType(AudioManager.STREAM_ALARM)
            .build()
        val format = AudioFormat.Builder()
            .setSampleRate(TransferCue.rate)
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
            .build()
        val min = AudioTrack.getMinBufferSize(TransferCue.rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val mode = if (pcm.size >= min) AudioTrack.MODE_STATIC else AudioTrack.MODE_STREAM
        val size = if (mode == AudioTrack.MODE_STATIC) pcm.size else maxOf(pcm.size, min)
        val track = try {
            AudioTrack.Builder()
                .setAudioAttributes(attributes)
                .setAudioFormat(format)
                .setTransferMode(mode)
                .setBufferSizeInBytes(size)
                .build()
        } catch (_: Exception) {
            return
        }
        if (track.state != AudioTrack.STATE_INITIALIZED) {
            track.release()
            return
        }
        focus(attributes)
        val written = track.write(pcm, 0, pcm.size)
        if (written <= 0) {
            track.release()
            return
        }
        track.setVolume(1f)
        track.play()
        val ms = written / 2 * 1000L / TransferCue.rate + 400
        main.postDelayed({
            runCatching { track.stop() }
            track.release()
        }, ms)
    }

    private fun focus(attributes: AudioAttributes) {
        val manager = app?.getSystemService(AudioManager::class.java) ?: return
        if (Build.VERSION.SDK_INT >= 26) {
            val request = android.media.AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
                .setAudioAttributes(attributes)
                .build()
            manager.requestAudioFocus(request)
        }
    }
}
