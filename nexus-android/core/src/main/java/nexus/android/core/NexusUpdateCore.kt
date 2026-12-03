package nexus.android.core

/**
 * Update from Settings › About through the Rust core: the signed latest.json, the version, and the APK's
 * SHA-256. The core does not touch the network; the app-update feature downloads.
 */
object NexusUpdateCore {
    init {
        System.loadLibrary("nexus_ffi")
        System.loadLibrary("nexus_jni")
    }

    val manifestUrl: String get() = nativeManifestUrl()
    val signatureUrl: String get() = nativeSignatureUrl()

    /** The offer as JSON (see ffi.md). Throws NexusException with the core's sentence when the list is not signed. */
    fun check(manifest: ByteArray, signature: ByteArray, current: String, kind: String): String =
        nativeCheck(manifest, signature, current, kind) ?: throw NexusException(4, "The update list could not be read.")

    /** Throws NexusException when the file is not the release file `name` of the signed list. */
    fun verifyFile(manifest: ByteArray, signature: ByteArray, name: String, path: String) =
        nativeVerifyFile(manifest, signature, name, path)

    @JvmStatic private external fun nativeManifestUrl(): String
    @JvmStatic private external fun nativeSignatureUrl(): String
    @JvmStatic private external fun nativeCheck(manifest: ByteArray, signature: ByteArray, current: String, kind: String): String?
    @JvmStatic private external fun nativeVerifyFile(manifest: ByteArray, signature: ByteArray, name: String, path: String)
}
