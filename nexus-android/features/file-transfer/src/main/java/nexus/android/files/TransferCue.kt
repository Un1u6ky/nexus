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

    fun samples(kind: Kind): FloatArray {
        val rate = rate.toDouble()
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

    fun pcm(kind: Kind): ByteArray {
        val mixed = samples(kind)
        val bytes = ByteArray(mixed.size * 2)
        for (index in mixed.indices) {
            val clamped = min(1f, max(-1f, mixed[index]))
            val value = (clamped * 30_000).toInt().toShort()
            bytes[index * 2] = (value.toInt() and 0xff).toByte()
            bytes[index * 2 + 1] = ((value.toInt() shr 8) and 0xff).toByte()
        }
        return bytes
    }
}
