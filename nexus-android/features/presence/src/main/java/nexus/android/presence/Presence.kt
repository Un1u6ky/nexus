package nexus.android.presence

import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.PowerManager
import java.util.UUID
import nexus.android.core.L
import nexus.android.core.PresenceKind
import nexus.android.core.PresenceState

/** What this phone tells trusted computers about itself. */
object PhonePresence {
    fun state(onScreen: Boolean, interactive: Boolean, locked: Boolean): PresenceKind = when {
        !interactive || locked -> PresenceKind.Locked
        onScreen -> PresenceKind.Active
        else -> PresenceKind.Background
    }

    fun label(kind: PresenceKind): String = when (kind) {
        PresenceKind.Active -> L.t("Active")
        PresenceKind.Idle -> L.t("Idle")
        PresenceKind.Locked -> L.t("Locked")
        PresenceKind.Background -> L.t("In background")
    }
}

/** What trusted computers told this phone about themselves. */
class PresenceBook {
    private val states = HashMap<UUID, PresenceState>()

    fun receive(json: String, from: UUID): Boolean {
        val state = PresenceState.decode(json) ?: return false
        states[from] = state
        return true
    }

    fun state(id: UUID): PresenceKind? = states[id]?.state
}

/** Follows the screen turning off, on, and being unlocked, and asks the app to send the new state. */
class PresenceWatcher(private val context: Context, private val changed: () -> Unit) {
    private var registered = false
    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = changed()
    }

    fun start() {
        if (registered) return
        registered = true
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        context.applicationContext.registerReceiver(receiver, filter)
    }

    fun stop() {
        if (!registered) return
        registered = false
        runCatching { context.applicationContext.unregisterReceiver(receiver) }
    }

    fun current(onScreen: Boolean): PresenceKind {
        val power = context.getSystemService(PowerManager::class.java)
        val keyguard = context.getSystemService(KeyguardManager::class.java)
        return PhonePresence.state(onScreen, power?.isInteractive != false, keyguard?.isKeyguardLocked == true)
    }
}
