package nexus.android

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.activity.result.contract.ActivityResultContracts
import androidx.fragment.app.FragmentActivity
import nexus.android.approval.DeviceApproval

/** Lock-screen confirmation. Kept off the main window so permission requests stay on ComponentActivity. */
class ApprovalActivity : FragmentActivity() {
    private val credential = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        complete(result.resultCode == Activity.RESULT_OK, null)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState != null && lastNonConfigurationInstance == null) {
            // A restarted process cannot resume the in-flight Keystore operation.
            finish()
            return
        }
        val reason = intent.getStringExtra(REASON).orEmpty()
        DeviceApproval.confirm(this, reason, savedInstanceState != null, credential::launch, ::complete)
    }

    private fun complete(ok: Boolean, message: String?) {
        setResult(
            if (ok) Activity.RESULT_OK else Activity.RESULT_CANCELED,
            Intent().putExtra(MESSAGE, message),
        )
        finish()
    }

    companion object {
        const val REASON = "reason"
        const val MESSAGE = "message"

        fun intent(context: Context, reason: String): Intent {
            return Intent(context, ApprovalActivity::class.java).putExtra(REASON, reason)
        }
    }
}
