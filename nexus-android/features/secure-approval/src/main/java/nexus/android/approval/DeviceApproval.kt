package nexus.android.approval

import android.app.KeyguardManager
import android.content.Intent
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import nexus.android.core.L

object DeviceApproval {
    private const val PAIRING_KEY = "nexus-pairing-approval"

    fun confirm(
        activity: FragmentActivity,
        reason: String,
        restored: Boolean,
        launchCredential: (Intent) -> Unit,
        done: (ok: Boolean, message: String?) -> Unit,
    ) {
        val keyguard = activity.getSystemService(KeyguardManager::class.java)
        if (keyguard?.isDeviceSecure != true) {
            done(false, L.t(ApprovalDecision.passcodeMessage))
            return
        }

        val title = L.t("Pairing")
        val strong = BiometricManager.Authenticators.BIOMETRIC_STRONG
        val supportsCredentialWithCrypto = Build.VERSION.SDK_INT >= 30

        fun confirmCredential() {
            // Before API 30, Android's separate screen-lock activity handles device credentials.
            @Suppress("DEPRECATION")
            val intent = keyguard.createConfirmDeviceCredentialIntent(title, reason)
            if (intent == null || runCatching { launchCredential(intent) }.isFailure) {
                done(false, ApprovalDecision.rejectedMessage)
            }
        }

        val prompt = BiometricPrompt(
            activity,
            ContextCompat.getMainExecutor(activity),
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    val cipher = result.cryptoObject?.cipher
                    val confirmed = cipher != null && runCatching { cipher.doFinal(byteArrayOf(1)) }.isSuccess
                    val decision = ApprovalDecision.outcome(confirmed, cancelled = false)
                    done(decision.ok, decision.message)
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    if (!supportsCredentialWithCrypto && errorCode in credentialFallbackErrors) {
                        confirmCredential()
                        return
                    }
                    val decision = ApprovalDecision.outcome(confirmed = false, cancelled = ApprovalDecision.cancelled(errorCode))
                    done(decision.ok, decision.message)
                }
            },
        )
        if (restored) return
        if (!supportsCredentialWithCrypto && BiometricManager.from(activity).canAuthenticate(strong) != BiometricManager.BIOMETRIC_SUCCESS) {
            confirmCredential()
            return
        }

        val info = BiometricPrompt.PromptInfo.Builder().setTitle(title).setSubtitle(reason)
        if (supportsCredentialWithCrypto) {
            info.setAllowedAuthenticators(strong or BiometricManager.Authenticators.DEVICE_CREDENTIAL)
        } else {
            info.setAllowedAuthenticators(strong).setNegativeButtonText(L.t("Use screen lock"))
        }
        try {
            prompt.authenticate(info.build(), BiometricPrompt.CryptoObject(pairingCipher()))
        } catch (_: Exception) {
            done(false, ApprovalDecision.rejectedMessage)
        }
    }

    private fun pairingCipher(): Cipher {
        val params = KeyGenParameterSpec.Builder(PAIRING_KEY, KeyProperties.PURPOSE_ENCRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setUserAuthenticationRequired(true)
        if (Build.VERSION.SDK_INT >= 30) {
            params.setUserAuthenticationParameters(
                0,
                KeyProperties.AUTH_BIOMETRIC_STRONG or KeyProperties.AUTH_DEVICE_CREDENTIAL,
            )
        }
        // The legacy default is biometric authorization for each use.
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(params.build())
        val key = generator.generateKey()
        return Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key) }
    }

    private val credentialFallbackErrors = setOf(
        BiometricPrompt.ERROR_NEGATIVE_BUTTON,
        BiometricPrompt.ERROR_HW_UNAVAILABLE,
        BiometricPrompt.ERROR_HW_NOT_PRESENT,
        BiometricPrompt.ERROR_NO_BIOMETRICS,
        BiometricPrompt.ERROR_LOCKOUT,
        BiometricPrompt.ERROR_LOCKOUT_PERMANENT,
    )
}
