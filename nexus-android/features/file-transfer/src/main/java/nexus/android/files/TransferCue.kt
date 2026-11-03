package nexus.android.files

import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

object TransferCue {
    const val rate = 48_000

    enum class Kind(val hertz: Double, val taps: Int) {
        Sending(523.0, 1),
        Sent(659.0, 2),
        Receiving(392.0, 1),
        Received(330.0, 2),
    }

    fun samples(kind: Kind, sampleRate: Int = rate): FloatArray {
        val rate = sampleRate.toDouble()
        val gap = 0.15
        val count = ((0.24 + gap * max(kind.taps - 1, 0)) * rate).toInt()
        val output = FloatArray(count)
        val length = (0.24 * rate).toInt()
        for (tap in 0 until kind.taps) {
            val begin = (tap * gap * rate).toInt()
            val level = if (tap == 0) 0.92f else 0.62f
            for (index in 0 until length) {
                val time = index / rate
                val body = exp(-time * 16)
                val click = exp(-time * 46)
                val sample = sin(2 * PI * kind.hertz * time) * body + sin(2 * PI * kind.hertz * 2.5 * time) * click * 0.28
                val slot = begin + index
                if (slot < output.size) output[slot] += sample.toFloat() * level
            }
        }
        return output
    }

    fun accepts(previous: Long?, now: Long): Boolean {
        if (previous == null) return true
        return now - previous >= 350
    }

    fun pcm(kind: Kind, sampleRate: Int = rate): ByteArray {
        val mixed = samples(kind, sampleRate)
        val bytes = ByteArray(mixed.size * 2)
        for (index in mixed.indices) {
            val clamped = min(1f, max(-1f, mixed[index]))
            val value = (clamped * 30_000).toInt().toShort()
            bytes[index * 2] = (value.toInt() and 0xff).toByte()
            bytes[index * 2 + 1] = ((value.toInt() shr 8) and 0xff).toByte()
        }
        return bytes
    }

    /** Same 16-bit WAV the iPhone player reads, so the knock is the same pitch. */
    fun wav(kind: Kind): ByteArray {
        val body = pcm(kind)
        val out = ByteArray(44 + body.size)
        "RIFF".encodeToByteArray().copyInto(out, 0)
        le32(out, 4, 36 + body.size)
        "WAVEfmt ".encodeToByteArray().copyInto(out, 8)
        le32(out, 16, 16)
        le16(out, 20, 1)
        le16(out, 22, 1)
        le32(out, 24, rate)
        le32(out, 28, rate * 2)
        le16(out, 32, 2)
        le16(out, 34, 16)
        "data".encodeToByteArray().copyInto(out, 36)
        le32(out, 40, body.size)
        body.copyInto(out, 44)
        return out
    }

    private fun le16(out: ByteArray, at: Int, value: Int) {
        out[at] = (value and 0xff).toByte()
        out[at + 1] = ((value shr 8) and 0xff).toByte()
    }

    private fun le32(out: ByteArray, at: Int, value: Int) {
        le16(out, at, value)
        le16(out, at + 2, value shr 16)
    }
}
