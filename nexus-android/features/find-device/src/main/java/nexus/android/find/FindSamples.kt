package nexus.android.find

import kotlin.math.PI
import kotlin.math.sin

object FindSamples {
    const val rate = 48_000
    const val seconds = 20
    const val count = rate * seconds

    fun frame(index: Int, sampleRate: Int = rate): Float {
        val time = index / sampleRate.toDouble()
        val cycle = time % 0.6
        if (cycle >= 0.22) return 0f
        val low = sin(2 * PI * 880 * time)
        val high = sin(2 * PI * 3520 * time)
        return (low * 0.62 + high * 0.33).toFloat()
    }

    fun write(into: ByteArray, start: Int, frames: Int, sampleRate: Int = rate) {
        for (offset in 0 until frames) {
            val sample = frame(start + offset, sampleRate)
            val value = (sample * Short.MAX_VALUE).toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
            into[offset * 2] = (value and 0xff).toByte()
            into[offset * 2 + 1] = ((value shr 8) and 0xff).toByte()
        }
    }
}
