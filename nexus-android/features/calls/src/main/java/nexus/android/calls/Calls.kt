package nexus.android.calls

import android.content.Intent
import android.net.Uri
import nexus.android.core.Calls

/**
 * A call a computer asked this phone to place. The dialer opens with the number and the person taps Call:
 * Nexus never places a call by itself, so it needs no phone permission.
 */
object PhoneDial {
    /** The digits and dial characters the dialer takes, or null when nothing is left to dial. */
    fun digits(number: String): String? {
        val clean = Calls.clean(number) ?: return null
        val kept = clean.filter { it.isDigit() || it in "+*#,;" }
        return kept.ifEmpty { null }
    }

    fun intent(number: String): Intent? {
        val digits = digits(number) ?: return null
        return Intent(Intent.ACTION_DIAL, Uri.fromParts("tel", digits, null)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
}
