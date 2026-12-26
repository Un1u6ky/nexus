package nexus.android.messages

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager

/** Phone-side Messages switch and the SMS permissions it asks Android for. */
object SmsSharing {
    val permissions = arrayOf(Manifest.permission.READ_SMS, Manifest.permission.SEND_SMS)

    fun readAllowed(context: Context): Boolean =
        context.checkSelfPermission(Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED

    fun sendAllowed(context: Context): Boolean =
        permissions.all { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    fun allowed(context: Context): Boolean = sendAllowed(context)
}
