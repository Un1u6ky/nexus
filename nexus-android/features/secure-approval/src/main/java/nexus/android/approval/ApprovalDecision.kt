package nexus.android.approval

object ApprovalDecision {
    const val passcodeMessage = "Set a device passcode before pairing a new device."
    const val rejectedMessage = "Pairing was not confirmed."

    /** [androidx.biometric.BiometricPrompt.ERROR_USER_CANCELED] */
    const val userCancel = 10

    /** [androidx.biometric.BiometricPrompt.ERROR_NEGATIVE_BUTTON] */
    const val appCancel = 13

    /** [androidx.biometric.BiometricPrompt.ERROR_CANCELED] */
    const val systemCancel = 5

    /** [androidx.biometric.BiometricPrompt.ERROR_LOCKOUT] */
    const val failed = 7

    data class Outcome(val ok: Boolean, val message: String?)

    fun cancelled(code: Int?): Boolean {
        return code == userCancel || code == appCancel || code == systemCancel
    }

    fun outcome(confirmed: Boolean, cancelled: Boolean): Outcome {
        if (confirmed) return Outcome(true, null)
        if (cancelled) return Outcome(false, null)
        return Outcome(false, rejectedMessage)
    }
}
