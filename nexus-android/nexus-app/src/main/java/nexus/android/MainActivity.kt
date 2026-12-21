package nexus.android

import android.Manifest
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Process
import android.os.SystemClock
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.enableEdgeToEdge
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.IntentCompat
import nexus.android.handoff.HandoffIncoming

/** The launch animation plays at most once per process. */
private val launchSplash = LaunchSplash()

class MainActivity : ComponentActivity() {
    companion object {
        const val OPEN_PHONE_NOTIFICATIONS = "nexus.android.OPEN_PHONE_NOTIFICATIONS"
    }

    private val model by lazy { nexus }
    private var asked = false

    private val approval = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        model.finishApproval(result.resultCode == RESULT_OK, result.data?.getStringExtra(ApprovalActivity.MESSAGE))
    }

    private val permissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        model.start()
        share(intent)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        model.requestApproval = { reason ->
            approval.launch(ApprovalActivity.intent(this, reason))
        }
        model.keepAwake = { awake ->
            if (awake) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
        val splash = launchSplash.take(
            firstCreate = savedInstanceState == null,
            sinceProcessStartMillis = SystemClock.uptimeMillis() - Process.getStartUptimeMillis(),
            shareLaunch = intent?.action == Intent.ACTION_SEND || intent?.action == Intent.ACTION_SEND_MULTIPLE,
        )
        setContent {
            var splashing by remember { mutableStateOf(splash) }
            Box(Modifier.fillMaxSize()) {
                NexusApp(model)
                if (splashing) SplashView { splashing = false }
            }
        }
        val missing = needed().filter { checkSelfPermission(it) != android.content.pm.PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) {
            model.start()
            share(intent)
        } else if (!asked) {
            asked = true
            permissions.launch(missing.toTypedArray())
        }
    }

    override fun onStart() {
        super.onStart()
        model.setActive(true)
    }

    override fun onStop() {
        model.setActive(false)
        super.onStop()
    }

    override fun onDestroy() {
        // The model outlives this window when Nexus runs in the background. Do not keep the old window in it.
        model.requestApproval = null
        model.keepAwake = null
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        share(intent)
    }

    private fun share(intent: Intent?) {
        if (intent == null) return
        if (intent.action == OPEN_PHONE_NOTIFICATIONS) {
            model.select("Notifications")
            setIntent(Intent(this, MainActivity::class.java))
            return
        }
        val text = HandoffIncoming.shared(intent)
        if (text != null && IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java) == null) {
            model.receiveText(text)
            setIntent(Intent(this, MainActivity::class.java))
            return
        }
        val uris = when (intent.action) {
            Intent.ACTION_SEND -> listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
            Intent.ACTION_SEND_MULTIPLE -> IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
            else -> return
        }
        if (uris.isEmpty()) return
        model.receiveShare(uris)
        setIntent(Intent(this, MainActivity::class.java))
    }

    private fun needed(): List<String> {
        val names = mutableListOf(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO)
        if (Build.VERSION.SDK_INT >= 33) {
            names += Manifest.permission.NEARBY_WIFI_DEVICES
            names += Manifest.permission.POST_NOTIFICATIONS
        }
        if (Build.VERSION.SDK_INT >= 31) {
            names += Manifest.permission.BLUETOOTH_SCAN
            names += Manifest.permission.BLUETOOTH_CONNECT
            names += Manifest.permission.BLUETOOTH_ADVERTISE
        } else {
            names += Manifest.permission.ACCESS_FINE_LOCATION
        }
        return names
    }
}
