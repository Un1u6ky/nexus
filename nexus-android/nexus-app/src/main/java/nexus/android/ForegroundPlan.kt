package nexus.android

/** One way into the foreground: whether the service asks Android for the camera, the microphone, and the sound types. */
data class ForegroundAsk(val camera: Boolean, val microphone: Boolean, val sound: Boolean)

/**
 * Since Android 11 a service has the camera and the microphone off screen only when it took those types while
 * Nexus was on screen, and Android 14 refuses them outright from the background. So the service takes both while
 * Nexus is open (standby) and keeps them for as long as it runs. A computer that opens the phone camera or
 * microphone later, with Nexus swiped away, then finds them ready instead of refused or silent.
 */
object ForegroundPlan {
    /**
     * What to ask for, best first. When Android refuses one, the next drops what it may refuse from the
     * background: first the types not held yet, then the sound types, and last everything but the connection.
     */
    fun asks(
        camera: Boolean,
        microphone: Boolean,
        sound: Boolean,
        standby: Boolean,
        cameraAllowed: Boolean,
        microphoneAllowed: Boolean,
        cameraHeld: Boolean,
        microphoneHeld: Boolean,
    ): List<ForegroundAsk> {
        val wantCamera = cameraHeld || (cameraAllowed && (camera || standby))
        val wantMicrophone = microphoneHeld || (microphoneAllowed && (microphone || standby))
        return listOf(
            ForegroundAsk(wantCamera, wantMicrophone, sound),
            ForegroundAsk(cameraHeld, microphoneHeld, sound),
            ForegroundAsk(cameraHeld, microphoneHeld, false),
            ForegroundAsk(false, false, false),
        ).distinct()
    }

    /** Whether the running service already has every type asked for, so only its notification has to change. */
    fun covered(asked: Int, held: Int): Boolean = asked and held.inv() == 0
}
