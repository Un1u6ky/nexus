package nexus.android.input

import kotlin.math.abs
import kotlin.math.hypot
import org.json.JSONObject

internal class TrackpadGesture {
    var emit: (JSONObject) -> Unit = {}
    var speed = 1f
    var natural = true
    var spaces = false
    var zoomEnabled = false
    var windowSwitcher = false
    var switchingWindows = false
        private set
    private var switchX = 0f
    private var peak = 0
    private var x = 0f
    private var y = 0f
    private var startX = 0f
    private var startY = 0f
    private var time = 0L
    private var moved = false
    private var pinching = false
    private var zoomSpan = 0f
    private var dragged = false
    private var switched = false
    private var tapTime = -1000L
    private var tapX = 0f
    private var tapY = 0f
    private var afterTap = false
    private var vx = 0f
    private var vy = 0f
    private var lastScroll = 0L
    fun hold() {
        if (peak == 1 && !moved) drag()
    }
    private fun delta(kind: String, dx: Float, dy: Float) = emit(event(kind).put("dx", dx.toDouble()).put("dy", dy.toDouble()))
    private fun button(down: Boolean) = emit(event("button").put("button", "left").put("down", down))
    private fun drag() {
        if (!dragged) button(true)
        dragged = true
    }
    private fun finishPinch() {
        if (pinching) emit(event("magnify-end"))
        pinching = false
    }

    private fun switchWindow(action: String) = emit(event("window-switch").put("action", action))

    fun holdWindowSwitcher() {
        if (switchingWindows) switchWindow("hold")
    }

    private fun finishWindowSwitcher(action: String) {
        if (switchingWindows) switchWindow(action)
        switchingWindows = false
    }

    fun cancel() {
        finishWindowSwitcher("cancel")
        finishPinch()
        if (dragged) button(false)
        dragged = false
        peak = 0
        tapTime = -1000
    }

    fun begin(px: Float, py: Float, now: Long) {
        moved = false
        pinching = false
        switched = false
        lastScroll = 0
        vx = 0f
        vy = 0f
        afterTap = now - tapTime < 300 && hypot(px - tapX, py - tapY) < 30
        tapTime = -1000
        contacts(1, px, py, now)
    }

    fun contacts(fingers: Int, px: Float, py: Float, now: Long, span: Float = 0f) {
        if (fingers > 3) finishWindowSwitcher("cancel")
        if (fingers > 1) {
            if (dragged) { button(false); dragged = false; moved = true }
        }
        if (fingers != 2 && pinching) {
            finishPinch()
            vx = 0f
            vy = 0f
        }
        if (fingers == 2) zoomSpan = span
        if (fingers > peak) { startX = px; startY = py; peak = fingers }
        x = px
        y = py
        time = now
    }

    fun motion(fingers: Int, px: Float, py: Float, now: Long, span: Float = 0f) {
        if (fingers != peak) return
        val travel = hypot(px - startX, py - startY)
        if (fingers == 2 && zoomEnabled && span > 0 && zoomSpan > 0) {
            val change = span - zoomSpan
            // Compare the movement of each finger to the motion of their midpoint.
            if (!moved && abs(change) / 2 > travel) {
                if (abs(change) < 16) return
                pinching = true
                moved = true
            }
            if (pinching) {
                val scale = (span / zoomSpan).toDouble()
                if (abs(scale - 1) < 0.01) return
                zoomSpan = span
                emit(event("magnify").put("scale", scale.coerceIn(0.5, 2.0)))
                return
            }
        }
        if (!dragged && !moved && travel < 6) return
        moved = true
        val dt = (now-time).coerceAtLeast(4).toFloat()
        val dx = px-x
        val dy = py-y
        when (peak) {
            1 -> {
                if (afterTap && !dragged) drag()
                val gain = speed * (0.55f + (hypot(dx, dy) / dt / 0.65f).coerceAtMost(2f))
                delta("move", dx*gain, dy*gain)
            }
            2 -> {
                val sign = if (natural) -1f else 1f
                delta("scroll", dx*sign, dy*sign)
                vx = dx*sign*16/dt
                vy = dy*sign*16/dt
                lastScroll = now
            }
            3 -> {
                if (windowSwitcher) {
                    val distance = px - (if (switchingWindows) switchX else startX)
                    if (abs(distance) >= 36 && (switchingWindows || abs(distance) > 1.4f * abs(py - startY))) {
                        switchingWindows = true
                        switchX = px
                        switchWindow(if (distance < 0) "next" else "previous")
                    }
                } else if (spaces && !switched && abs(px-startX) >= 36 && abs(px-startX) > 1.4f*abs(py-startY)) {
                    switched = true
                    emit(event("space").put("direction", if (px < startX) "next" else "previous"))
                }
            }
        }
        x = px
        y = py
        time = now
    }

    fun end(now: Long, duration: Long): Boolean {
        finishWindowSwitcher("commit")
        val inertia = peak == 2 && moved && !pinching && lastScroll > 0 && now - lastScroll < 120
        finishPinch()
        if (dragged) button(false)
        else if (!moved && peak in 1..3 && duration < 450) {
            emit(event("click").put("button", listOf("left", "right", "middle")[peak - 1]).put("count", 1))
            if (peak == 1) {
                tapTime = now
                tapX = startX
                tapY = startY
            }
        }
        dragged = false
        peak = 0
        return inertia
    }

    fun coast(): Boolean {
        if (hypot(vx, vy) < 0.4f) return false
        delta("scroll", vx, vy)
        vx *= 0.89f
        vy *= 0.89f
        return true
    }
}
