package nexus.android.camera

object CameraFrame {
    /**
     * Half turn from the sensor's upright angle. 90° and 270° stay quarter turns, so a
     * 1920×1080 buffer is encoded as 1080×1920 and the picture keeps its aspect.
     */
    const val extraDegrees = 180

    fun displayAngle(sensor: Int): Int = (sensor + extraDegrees) % 360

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

    /** Largest camera size that fits the cap. Full HD is 1920×1080. */
    fun choose(sizes: List<Pair<Int, Int>>, capW: Int, capH: Int): Pair<Int, Int> {
        val fitting = sizes.filter { fits(it.first, it.second, capW, capH) }
        val picked = fitting.maxByOrNull { it.first * it.second }
        if (picked != null && picked.first >= 16 && picked.second >= 16) return picked
        return 1920 to 1080
    }

    fun outputSize(width: Int, height: Int, sensor: Int): Pair<Int, Int> {
        val angle = displayAngle(sensor)
        return if (angle == 90 || angle == 270) height to width else width to height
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
