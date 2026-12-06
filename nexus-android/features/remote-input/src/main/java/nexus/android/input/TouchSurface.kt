package nexus.android.input

import android.content.Context
import android.view.MotionEvent
import android.view.View
import kotlin.math.hypot

/** Rebase the centroid whenever the number of fingers changes. Distances are in dp. */
internal class TouchSurface(context: Context) : View(context) {
    val gesture = TrackpadGesture()
    private val hold = Runnable { gesture.hold() }
    private val keepSwitcherOpen = object : Runnable {
        override fun run() {
            if (gesture.switchingWindows) {
                gesture.holdWindowSwitcher()
                postDelayed(this, 750)
            }
        }
    }
    private val coast = object : Runnable {
        override fun run() {
            if (gesture.coast()) postOnAnimation(this)
        }
    }

    private fun cancel() {
        removeCallbacks(coast)
        removeCallbacks(keepSwitcherOpen)
        removeCallbacks(hold)
        gesture.cancel()
    }

    override fun onDetachedFromWindow() {
        cancel()
        super.onDetachedFromWindow()
    }

    override fun onTouchEvent(e: MotionEvent): Boolean {
        val action = e.actionMasked
        if (action == MotionEvent.ACTION_CANCEL) { cancel(); return true }
        if (action == MotionEvent.ACTION_UP) {
            removeCallbacks(keepSwitcherOpen)
            removeCallbacks(hold)
            if (gesture.end(e.eventTime, e.eventTime - e.downTime)) postOnAnimation(coast)
            return true
        }
        val count = e.pointerCount
        val lifting = action == MotionEvent.ACTION_POINTER_UP
        val fingers = if (lifting) count-1 else count
        var px = 0f
        var py = 0f
        for (i in 0 until count) {
            if (lifting && i == e.actionIndex) continue
            px += e.getX(i)
            py += e.getY(i)
        }
        val scale = fingers * resources.displayMetrics.density
        px /= scale
        py /= scale
        val span = if (fingers == 2) {
            val first = if (lifting && e.actionIndex == 0) 1 else 0
            val second = if (lifting && e.actionIndex <= 1) 2 else 1
            hypot(e.getX(first) - e.getX(second), e.getY(first) - e.getY(second)) / resources.displayMetrics.density
        } else 0f
        when (action) {
            MotionEvent.ACTION_DOWN -> {
                removeCallbacks(coast)
                gesture.begin(px, py, e.eventTime)
                postDelayed(hold, 450)
            }
            MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_POINTER_UP -> {
                removeCallbacks(hold)
                gesture.contacts(fingers, px, py, e.eventTime, span)
            }
            MotionEvent.ACTION_MOVE -> {
                val wasSwitching = gesture.switchingWindows
                gesture.motion(fingers, px, py, e.eventTime, span)
                if (!wasSwitching && gesture.switchingWindows) {
                    removeCallbacks(keepSwitcherOpen)
                    postDelayed(keepSwitcherOpen, 750)
                }
            }
        }
        return true
    }
}
