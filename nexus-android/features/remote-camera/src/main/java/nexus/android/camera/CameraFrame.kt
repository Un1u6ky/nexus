package nexus.android.camera

object CameraFrame {
    /**
     * One clockwise quarter from the sensor's upright angle. The previous half-turn
     * left the picture upside down. 90° and 270° still swap the frame so the aspect stays.
     */
    const val extraDegrees = 90

    fun displayAngle(sensor: Int, held: Int = 0): Int = (sensor + extraDegrees + held) % 360

    /**
     * Portrait and upside down keep the upright picture. Landscape turns with the phone.
     * The two landscape sides are exchanged so a phone lying on its side is not upside down.
     * A flat phone reports a negative angle and is ignored.
     */
    fun heldAngle(degrees: Int): Int? {
        if (degrees < 0) return null
        return when (((degrees + 45) / 90 * 90) % 360) {
            90 -> 270
            270 -> 90
            else -> 0
        }
    }

    fun caps(maxWidth: Int, maxHeight: Int): Pair<Int, Int> {
        val capW = if (maxWidth > 0) minOf(1920, maxWidth) else 1920
        val capH = if (maxHeight > 0) minOf(1080, maxHeight) else 1080
        return capW to capH
    }

    fun fits(width: Int, height: Int, capW: Int, capH: Int): Boolean {
        val longSide = maxOf(width, height)
        val shortSide = minOf(width, height)
        return longSide <= maxOf(capW, capH) && shortSide <= minOf(capW, capH)
    }

    /** Largest listed size that fits the cap. If none fit, the smallest size the sensor actually offers. */
    fun choose(sizes: List<Pair<Int, Int>>, capW: Int, capH: Int): Pair<Int, Int>? {
        val real = sizes.filter { it.first >= 16 && it.second >= 16 }
        if (real.isEmpty()) return null
        val fitting = real.filter { fits(it.first, it.second, capW, capH) }
        val pool = if (fitting.isNotEmpty()) fitting else real
        val score: (Pair<Int, Int>) -> Long = { it.first.toLong() * it.second }
        return if (fitting.isNotEmpty()) pool.maxByOrNull(score) else pool.minByOrNull(score)
    }

    /**
     * Encoder size for the picture that actually goes out.
     * The camera buffer stays in sensor orientation, and SurfaceTexture's matrix turns it
     * upright, swapping the sides on a 90° or 270° sensor. The extra shader turn swaps
     * them only at 90° and 270°. One swap needs a portrait buffer; two swaps land back
     * on the sensor's own shape. A landscape buffer around a portrait picture is what
     * stretched the Android image.
     */
    fun outputSize(width: Int, height: Int, sensor: Int, held: Int = 0): Pair<Int, Int> {
        val matrixSwaps = sensor % 180 == 90
        val shaderSwaps = displayAngle(sensor, held) % 180 == 90
        return if (matrixSwaps != shaderSwaps) height to width else width to height
    }

    /** Clockwise sensor rotation plus [extraDegrees], then a left-right mirror for the front camera. */
    fun source(dx: Int, dy: Int, outW: Int, width: Int, height: Int, sensor: Int, mirror: Boolean): Pair<Int, Int> {
        val x = if (mirror) outW - 1 - dx else dx
        return when (displayAngle(sensor)) {
            90 -> dy to (height - 1 - x)
            270 -> (width - 1 - dy) to x
            180 -> (width - 1 - x) to (height - 1 - dy)
            else -> x to dy
        }
    }

    /** Same mapping as [source], in 0..1 texture coordinates with the origin at the top left. */
    fun texture(u: Float, v: Float, sensor: Int, mirror: Boolean): Pair<Float, Float> {
        val x = if (mirror) 1f - u else u
        return when (displayAngle(sensor)) {
            90 -> v to (1f - x)
            270 -> (1f - v) to x
            180 -> (1f - x) to (1f - v)
            else -> x to v
        }
    }

    /** Chroma is half the luma resolution. Sampling it with luma coordinates reads off the plane and turns that half green. */
    fun chromaIndex(sx: Int, sy: Int, rowStride: Int, pixelStride: Int): Int {
        return (sy / 2) * rowStride + (sx / 2) * pixelStride
    }

    fun reportedFps(ranges: List<Pair<Int, Int>>, asked: Int): Int {
        val cap = if (asked > 0) minOf(60, asked) else 30
        if (ranges.any { cap in it.first..it.second }) return cap
        val closest = ranges.minByOrNull { kotlin.math.abs(it.second - cap) } ?: return cap
        return minOf(closest.second, 60)
    }

    fun controlRange(ranges: List<Pair<Int, Int>>, fps: Int): Pair<Int, Int>? {
        ranges.firstOrNull { fps in it.first..it.second }?.let { return it }
        return ranges.maxByOrNull { it.second }
    }
}
