package nexus.android.appupdate

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build

/** The PackageInstaller session's answer: Android's confirmation to show, or how the install ended. */
class InstallReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                val confirm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_INTENT)
                }
                confirm?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)?.let { runCatching { context.startActivity(it) } }
            }
            PackageInstaller.STATUS_SUCCESS -> AppUpdater.clear(context.cacheDir)
            else -> {
                AppUpdater.clear(context.cacheDir)
                UpdateStatus.failed?.invoke(AppUpdater.INSTALL_FAILED)
            }
        }
    }
}

/** Where InstallReceiver reports a failed install to an open window. */
object UpdateStatus {
    @Volatile var failed: ((String) -> Unit)? = null
}
