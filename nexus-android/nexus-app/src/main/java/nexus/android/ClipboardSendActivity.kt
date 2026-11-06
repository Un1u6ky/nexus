package nexus.android

import android.app.Activity
import android.os.Bundle
import android.widget.Toast

/**
 * The Send clipboard action in the Nexus notification. Android lets only the app on screen read the clipboard,
 * so this invisible window takes focus for a moment, sends what was copied, and closes.
 */
class ClipboardSendActivity : Activity() {
    private var sent = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        nexus.startInBackground()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus || sent) return
        sent = true
        Toast.makeText(this, nexus.sendClipboardFromNotification(), Toast.LENGTH_SHORT).show()
        finish()
    }
}
