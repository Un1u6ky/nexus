package nexus.android.approval

import android.app.KeyguardManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.fragment.app.FragmentActivity
import java.util.concurrent.Executor
import nexus.android.core.L

object DeviceApproval {
    fun confirm(activity: FragmentActivity, reason: String, done: (ok: Boolean, message: String?) -> Unit) {
        val main = Handler(Looper.getMainLooper())
        val keyguard = activity.getSystemService(KeyguardManager::class.java)
        if (keyguard?.isDeviceSecure != true) {
            main.post { done(false, L.t(ApprovalDecision.passcodeMessage)) }
            return
        }
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle(L.t("Pairing"))
            .setSubtitle(reason)
        if (Build.VERSION.SDK_INT >= 30) {
            info.setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL,
            )
        } else {
            @Suppress("DEPRECATION")
            info.setDeviceCredentialAllowed(true)
        }
        val executor = Executor { command ->
            if (Looper.myLooper() == Looper.getMainLooper()) command.run() else main.post(command)
        }
        val prompt = BiometricPrompt(
            activity,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    val decision = ApprovalDecision.outcome(confirmed = true, cancelled = false)
                    done(decision.ok, decision.message)
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    val decision = ApprovalDecision.outcome(confirmed = false, cancelled = ApprovalDecision.cancelled(errorCode))
                    done(decision.ok, decision.message)
                }
            },
        )
        try {
            prompt.authenticate(info.build())
        } catch (_: Exception) {
            done(false, ApprovalDecision.rejectedMessage)
        }
    }
}
