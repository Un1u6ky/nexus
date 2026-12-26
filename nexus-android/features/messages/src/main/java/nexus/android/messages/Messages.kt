package nexus.android.messages

import android.content.Intent
import android.net.Uri
import nexus.android.core.MessageCompose
import nexus.android.core.Messages

/**
 * A message a computer asked this phone to write. The Messages app opens with the recipients and the text, and
 * the person taps Send. Direct SMS uses the separate, opt-in send request.
 */
object MessageIntent {
    fun of(message: MessageCompose): Intent =
        Intent(Intent.ACTION_SENDTO, Uri.parse(Messages.address(message)))
            .putExtra("sms_body", message.body)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

    /** One line for the notification: who it is for and the start of the text. */
    fun summary(message: MessageCompose): String {
        val to = message.recipients.joinToString(", ")
        val text = message.body.lineSequence().firstOrNull().orEmpty().take(80)
        return listOf(to, text).filter { it.isNotBlank() }.joinToString(" · ")
    }
}
