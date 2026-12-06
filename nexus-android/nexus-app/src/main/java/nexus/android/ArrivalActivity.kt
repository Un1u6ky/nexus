package nexus.android

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Bundle
import nexus.android.core.Handoff

/** Opens the browser, dialer, or message composer after a tap on an arrival notification. */
class ArrivalActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) {
            destination()?.let { runCatching { startActivity(it) } }
        }
        finish()
    }

    private fun destination(): Intent? {
        val data = intent.data ?: return null
        val action = intent.action
        val allowed = when (action) {
            Intent.ACTION_VIEW -> Handoff.link(data.toString()) == data.toString()
            Intent.ACTION_DIAL -> data.scheme == "tel"
            Intent.ACTION_SENDTO -> data.scheme == "smsto"
            else -> false
        }
        if (!allowed) return null

        return Intent(action, data).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).apply {
            if (action == Intent.ACTION_SENDTO) {
                putExtra(SMS_BODY, intent.getStringExtra(SMS_BODY))
            }
        }
    }

    companion object {
        private const val SMS_BODY = "sms_body"

        fun intent(context: Context, target: Intent): Intent =
            Intent(context, ArrivalActivity::class.java)
                .setAction(target.action)
                .setData(target.data)
                .putExtra(SMS_BODY, target.getStringExtra(SMS_BODY))
    }
}
