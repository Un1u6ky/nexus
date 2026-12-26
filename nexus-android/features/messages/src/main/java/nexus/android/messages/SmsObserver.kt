package nexus.android.messages

import android.content.Context
import android.database.ContentObserver as AndroidContentObserver
import android.net.Uri
import android.os.Handler
import android.provider.Telephony.Sms
import java.util.concurrent.Executor

/**
 * Watches the SMS database for new inbox messages and for any change (read state, deletion,
 * messages sent from the default app). Queries run off the main thread; callbacks arrive on main.
 */
class SmsObserver(
    context: Context,
    private val io: Executor,
    private val main: Handler,
    private val allowed: () -> Boolean,
    private val onIncoming: (String) -> Unit,
    private val onChanged: () -> Unit,
) {
    private val app = context.applicationContext
    private val store = SmsStore(app)
    private var started = false
    private var ready = false
    private var pending = false
    private var checking = false
    private var watermark = 0L
    private var run = 0

    private val observer = object : AndroidContentObserver(main) {
        override fun onChange(selfChange: Boolean) = touched()
        override fun onChange(selfChange: Boolean, uri: Uri?) = touched()
        private fun touched() {
            if (!started) return
            if (!ready) pending = true else schedule()
        }
    }

    fun start() {
        if (started) return
        started = true
        ready = false
        pending = false
        checking = false
        watermark = 0
        val token = ++run
        runCatching { app.contentResolver.registerContentObserver(Sms.CONTENT_URI, true, observer) }
        io.execute {
            val mark = runCatching { store.newest() }.getOrNull()
            main.post {
                if (started && token == run) loaded(mark)
            }
        }
    }

    fun stop() {
        if (!started) return
        started = false
        ready = false
        pending = false
        run++
        runCatching { app.contentResolver.unregisterContentObserver(observer) }
    }

    private fun loaded(mark: Long?) {
        if (!started) return
        if (mark == null) {
            stop()
            return
        }
        watermark = mark.coerceAtLeast(0)
        ready = true
        if (pending) {
            pending = false
            schedule()
        }
    }

    private fun schedule() {
        if (!started || !ready) return
        if (checking) {
            pending = true
            return
        }
        checking = true
        val token = run
        val after = watermark
        io.execute {
            val emitted = ArrayList<String>()
            val last = runCatching { store.incoming(after, allowed) { json -> emitted.add(json.toString()) } }.getOrNull()
            main.post {
                if (started && token == run) checked(last, emitted)
            }
        }
    }

    private fun checked(last: Long?, emitted: List<String>) {
        checking = false
        if (!started) return
        if (last != null) {
            if (last > watermark) watermark = last
            if (allowed()) {
                emitted.forEach(onIncoming)
                onChanged()
            }
        }
        if (pending) {
            pending = false
            schedule()
        }
    }
}
