package nexus.android.audio

import kotlin.math.log10
import kotlin.math.sqrt

/** How loud a block of 16-bit little-endian mono PCM is, from 0 (silence) to 1, on a 50 dB scale like a level meter. */
object MicLevel {
    private const val FLOOR_DB = -50.0

    fun of(pcm: ByteArray): Float {
        val samples = pcm.size / 2
        if (samples == 0) return 0f
        var sum = 0.0
        for (index in 0 until samples) {
            val low = pcm[index * 2].toInt() and 0xFF
            val high = pcm[index * 2 + 1].toInt()
            val sample = ((high shl 8) or low).toShort().toDouble() / 32768.0
            sum += sample * sample
        }
        val rms = sqrt(sum / samples)
        if (rms <= 0.0) return 0f
        val db = 20 * log10(rms)
        return ((db - FLOOR_DB) / -FLOOR_DB).coerceIn(0.0, 1.0).toFloat()
    }
}
