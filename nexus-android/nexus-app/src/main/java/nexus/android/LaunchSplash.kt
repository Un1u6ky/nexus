package nexus.android

/**
 * When the window opens with the launch animation, and where that animation is at a given moment. The same steps
 * and timing as on the Mac and the iPhone.
 *
 * The animation plays once, when the window first opens in a launch the user started by hand: the first launch,
 * and a launch after Nexus was swiped away or stopped. A launch at boot, opening a Nexus that already runs in the
 * background, a window that comes back from the background or turns with the screen, and a launch that only takes
 * a shared file or text open straight onto the app.
 */
class LaunchSplash {
    /** The five steps of the animation, as in the concept: background, logo, light pulse, text, then the app. */
    enum class Step { Background, Logo, Pulse, Text, App }

    var used = false
        private set

    /**
     * Whether the window that opens now gets the animation. Only the first window of a process asks, so any later
     * one gets no. [firstCreate] is false for a window Android rebuilds (a turn, a language change).
     */
    fun take(firstCreate: Boolean, sinceProcessStartMillis: Long, shareLaunch: Boolean): Boolean {
        val due = !used && firstCreate && !shareLaunch && sinceProcessStartMillis < LAUNCH_WINDOW_MILLIS
        used = true
        return due
    }

    companion object {
        /** When each step starts, in seconds from the start of the animation. */
        const val LOGO_START = 0.2f
        const val PULSE_START = 0.5f
        const val TEXT_START = 0.7f
        const val APP_START = 0.9f
        /** The progress bar is full here, and the animation fades into the app. */
        const val DURATION = 1.0f
        /** How long the animation takes to fade into the app, in milliseconds. */
        const val FADE_MILLIS = 300
        /** A window that first opens later than this after the process started opens a Nexus that already runs. */
        const val LAUNCH_WINDOW_MILLIS = 3_000L

        fun step(time: Float): Step = when {
            time < LOGO_START -> Step.Background
            time < PULSE_START -> Step.Logo
            time < TEXT_START -> Step.Pulse
            time < APP_START -> Step.Text
            else -> Step.App
        }

        /** How far [time] is through [from]…[to], from 0 to 1, eased out so a step settles softly. */
        fun progress(time: Float, from: Float, to: Float): Float {
            if (to <= from) return if (time >= to) 1f else 0f
            val linear = ((time - from) / (to - from)).coerceIn(0f, 1f)
            val rest = 1f - linear
            return 1f - rest * rest * rest
        }
    }
}
