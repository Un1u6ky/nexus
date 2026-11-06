package nexus.android

import android.app.Application

/**
 * Owns the one AppModel for the whole process. The window, the background service, the boot receiver, and the
 * notification action all use it, so the core keeps running after the window closes.
 */
class NexusApplication : Application() {
    val model: AppModel by lazy { AppModel(this) }
}

val android.content.Context.nexus: AppModel
    get() = (applicationContext as NexusApplication).model
