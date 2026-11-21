package nexus.android.core

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Seals the device key with an AES key that lives in Android Keystore (StrongBox when the phone has it,
 * otherwise the TEE). The AES key never leaves the store, so identity.json alone does not give the device key.
 * The Rust core calls [seal] and [open] through the JNI key store.
 */
object KeyVault {
    const val STORE = "android-keystore"
    private const val PROVIDER = "AndroidKeyStore"
    private const val ALIAS = "nexus.device-key"
    private const val VERSION: Byte = 1
    private const val IV_LENGTH = 12
    private const val TAG_BITS = 128

    /** Key in, `[version][iv][ciphertext+tag]` out. Null when the store refused. */
    @JvmStatic
    fun seal(account: String, key: ByteArray): ByteArray? = runCatching {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secret(create = true))
        cipher.updateAAD(account.toByteArray())
        val sealed = cipher.doFinal(key)
        val iv = cipher.iv
        require(iv.size == IV_LENGTH)
        byteArrayOf(VERSION) + iv + sealed
    }.getOrNull()

    /** Sealed blob in, device key out. Null when the store has no key or the blob is not ours. */
    @JvmStatic
    fun open(account: String, blob: ByteArray): ByteArray? = runCatching {
        require(blob.size > 1 + IV_LENGTH && blob[0] == VERSION)
        val key = secret(create = false) ?: return null
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, blob, 1, IV_LENGTH))
        cipher.updateAAD(account.toByteArray())
        cipher.doFinal(blob, 1 + IV_LENGTH, blob.size - 1 - IV_LENGTH)
    }.getOrNull()

    /**
     * A device key sealed on another phone (a restored backup) or after the app's data was wiped cannot be
     * opened here. Moves that identity aside so the core makes a new one instead of failing to start.
     * Returns true when it moved one.
     */
    @JvmStatic
    fun setAsideForeignIdentity(dataDir: File): Boolean = setAsideIfKeyGone(dataDir) { hasKey() }

    /**
     * Moves identity.json aside only when [keyPresent] says the store answered and has no key. A store that
     * throws (a Keystore that is busy or not ready yet right after boot) leaves the file alone: it used to count
     * as "no key", and a passing error gave the phone a new identity and lost every pairing without a word.
     */
    internal fun setAsideIfKeyGone(dataDir: File, keyPresent: () -> Boolean): Boolean {
        val file = File(dataDir, "identity.json")
        if (!file.isFile) return false
        val text = runCatching { file.readText() }.getOrNull() ?: return false
        if (!text.contains("\"privateKeyStore\"") || !text.contains("\"$STORE\"")) return false
        val present = runCatching(keyPresent).getOrElse { return false }
        if (present) return false
        return file.renameTo(File(dataDir, "identity-unreadable-${System.currentTimeMillis()}.json"))
    }

    /** Whether Android Keystore holds the AES key. Throws when the store itself cannot be read. */
    private fun hasKey(): Boolean {
        val store = KeyStore.getInstance(PROVIDER).apply { load(null) }
        return store.containsAlias(ALIAS)
    }

    private fun secret(create: Boolean): SecretKey? {
        val store = KeyStore.getInstance(PROVIDER).apply { load(null) }
        (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        if (!create) return null
        if (Build.VERSION.SDK_INT >= 28) {
            // StrongBoxUnavailableException and older StrongBox chips that refuse AES-256 fall back to the TEE.
            try {
                return generate(strongBox = true)
            } catch (_: Exception) {
            }
        }
        return generate(strongBox = false)
    }

    private fun generate(strongBox: Boolean): SecretKey {
        val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
        if (strongBox && Build.VERSION.SDK_INT >= 28) spec.setIsStrongBoxBacked(true)
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER)
        generator.init(spec.build())
        return generator.generateKey()
    }
}
