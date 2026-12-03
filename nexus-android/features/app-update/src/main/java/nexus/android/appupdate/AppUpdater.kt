package nexus.android.appupdate

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.provider.Settings
import nexus.android.core.NexusException
import nexus.android.core.NexusUpdateCore
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

/**
 * Settings › About › Check for updates and Update. Nexus goes to the internet only from these two buttons:
 * nothing here runs at start, on a timer, or in WorkManager. Only github.com is asked, with a plain GET and the
 * User-Agent "Nexus". The APK goes to Android through a PackageInstaller session; Android refuses one that is
 * not signed with the same key as the installed Nexus.
 */
class AppUpdater(private val context: Context, private val currentVersion: String) {
    private var manifest: ByteArray? = null
    private var signature: ByteArray? = null

    /** Blocking: call it off the main thread. */
    fun check(): UpdateOffer {
        val json = try {
            getSmall(NexusUpdateCore.manifestUrl)
        } catch (e: NotFound) {
            throw UpdateException(NO_LIST)
        } catch (e: IOException) {
            throw UpdateException(NO_NETWORK)
        }
        val sig = try {
            getSmall(NexusUpdateCore.signatureUrl)
        } catch (e: NotFound) {
            throw UpdateException(NO_LIST)
        } catch (e: IOException) {
            throw UpdateException(NO_NETWORK)
        }
        val text = core { NexusUpdateCore.check(json, sig, currentVersion, KIND) }
        manifest = json
        signature = sig
        return UpdateOffer.parse(text)
    }

    /** Downloads the APK into the app's cache with progress from 0 to 1 and checks it against the signed list. */
    fun download(offer: UpdateOffer, progress: (Float) -> Unit): File {
        val file = offer.file ?: throw UpdateException(BAD_LIST)
        val json = manifest ?: throw UpdateException(BAD_LIST)
        val sig = signature ?: throw UpdateException(BAD_LIST)
        val target = downloadFile(context.cacheDir, file)
        target.parentFile?.mkdirs()
        try {
            val connection = open(file.url)
            try {
                connection.inputStream.use { input ->
                    target.outputStream().use { output ->
                        val buffer = ByteArray(1 shl 16)
                        var done = 0L
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            done += read
                            if (done > file.size) break
                            output.write(buffer, 0, read)
                            progress(if (file.size == 0L) 1f else done.toFloat() / file.size)
                        }
                    }
                }
            } finally {
                connection.disconnect()
            }
        } catch (e: IOException) {
            target.delete()
            throw UpdateException(NO_NETWORK)
        }
        try {
            core { NexusUpdateCore.verifyFile(json, sig, file.name, target.absolutePath) }
        } catch (e: UpdateException) {
            target.delete()
            throw e
        }
        return target
    }

    /** Android lets Nexus install apps only after the person allows it once in Settings. */
    fun mayInstall(): Boolean = context.packageManager.canRequestPackageInstalls()

    fun installSettings(): Intent =
        Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

    /**
     * Hands the checked APK to Android. Android 12 and later install without asking when Nexus installed the
     * current version itself; otherwise Android shows its own confirmation (InstallReceiver opens it).
     * Android stops Nexus to replace it; BootReceiver starts it again in the background when that is on.
     */
    fun install(apk: File) {
        val installer = context.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(context.packageName)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
            }
        }
        try {
            val id = installer.createSession(params)
            installer.openSession(id).use { session ->
                session.openWrite("nexus.apk", 0, apk.length()).use { output ->
                    apk.inputStream().use { it.copyTo(output) }
                    session.fsync(output)
                }
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
                val intent = Intent(context, InstallReceiver::class.java).setPackage(context.packageName)
                val pending = PendingIntent.getBroadcast(context, id, intent, flags)
                session.commit(pending.intentSender)
            }
        } catch (e: IOException) {
            throw UpdateException(INSTALL_FAILED)
        } catch (e: SecurityException) {
            throw UpdateException(NOT_ALLOWED)
        }
    }

    private fun open(url: String): HttpURLConnection {
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.instanceFollowRedirects = true
        connection.connectTimeout = 15_000
        connection.readTimeout = 30_000
        connection.setRequestProperty("User-Agent", "Nexus")
        val code = connection.responseCode
        if (code !in 200..299) {
            connection.disconnect()
            if (code == 404) throw NotFound()
            throw IOException(code.toString())
        }
        return connection
    }

    /** GitHub answers, but the newest release carries no latest.json. */
    private class NotFound : IOException()

    private fun getSmall(url: String): ByteArray {
        val connection = open(url)
        try {
            connection.inputStream.use { input ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(16_384)
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    out.write(buffer, 0, read)
                    if (out.size() > MANIFEST_LIMIT) throw UpdateException(BAD_LIST)
                }
                return out.toByteArray()
            }
        } finally {
            connection.disconnect()
        }
    }

    private fun <T> core(call: () -> T): T = try {
        call()
    } catch (e: NexusException) {
        throw UpdateException(e.message ?: BAD_LIST)
    }

    companion object {
        const val KIND = "android-apk"
        const val NO_NETWORK = "Could not reach GitHub. Check the internet connection and try again."
        const val NO_LIST = "The newest Nexus release has no update list yet."
        const val BAD_LIST = "The update list could not be read."
        const val INSTALL_FAILED = "Android did not install the update."
        const val NOT_ALLOWED = "Allow Nexus to install apps, then press Update again."
        private const val MANIFEST_LIMIT = 256 * 1024

        /** The APK lives in the app's own cache, in a folder of its own, under the name from the signed list. */
        fun downloadFile(cache: File, file: UpdateFile): File = File(File(cache, "update"), file.name)

        /** Older downloads, removed before a new one and after Android took the APK. */
        fun clear(cache: File) {
            File(cache, "update").listFiles()?.forEach { it.delete() }
        }
    }
}
