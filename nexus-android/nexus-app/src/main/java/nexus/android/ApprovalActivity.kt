package nexus.android

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.fragment.app.FragmentActivity
import nexus.android.approval.DeviceApproval

/** Lock-screen confirmation. Kept off the main window so permission requests stay on ComponentActivity. */
class ApprovalActivity : FragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val reason = intent.getStringExtra(REASON).orEmpty()
        DeviceApproval.confirm(this, reason) { ok, message ->
            setResult(
                if (ok) Activity.RESULT_OK else Activity.RESULT_CANCELED,
                Intent().putExtra(MESSAGE, message),
            )
            finish()
        }
    }

    companion object {
        const val REASON = "reason"
        const val MESSAGE = "message"

        fun intent(context: Context, reason: String): Intent {
            return Intent(context, ApprovalActivity::class.java).putExtra(REASON, reason)
        }
    }
}
