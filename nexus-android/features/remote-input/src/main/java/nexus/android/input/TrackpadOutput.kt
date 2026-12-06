package nexus.android.input

import android.os.Handler
import android.os.Looper
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import nexus.android.core.FeatureName
import nexus.android.core.FeatureWire
import org.json.JSONObject

internal fun event(kind: String): JSONObject = FeatureWire.body(FeatureName.REMOTE_INPUT, kind)

internal fun typing(value: String): List<JSONObject> = buildList {
    val piece = StringBuilder()
    var bytes = 0
    fun flush() {
        if (piece.isNotEmpty()) add(event("text").put("text", piece.toString()))
        piece.clear()
        bytes = 0
    }
    value.replace("\r\n", "\n").codePoints().forEach { cp ->
        if (cp == 10 || cp == 13) {
            flush()
            add(event("key").put("key", "enter"))
        } else if (!Character.isISOControl(cp)) {
            val text = String(Character.toChars(cp))
            val size = text.toByteArray().size
            if (bytes + size > 1024) flush()
            piece.append(text)
            bytes += size
        }
    }
    flush()
}

class TrackpadOutput(private val write: (String) -> Unit) {
    companion object {
        private val writer = Executors.newSingleThreadScheduledExecutor()
    }
    var onFailure: () -> Unit = {}
    private val main = Handler(Looper.getMainLooper())
    private val queue = ArrayDeque<JSONObject>()
    private var writing = false

    @Synchronized fun send(message: JSONObject) {
        val kind = message.getString("kind")
        val motion = kind == "move" || kind == "scroll"
        val tail = queue.lastOrNull()
        if (motion && tail?.getString("kind") == kind) {
            for (axis in listOf("dx", "dy")) tail.put(axis, tail.getDouble(axis) + message.getDouble(axis))
        } else queue.addLast(message)
        if (!writing) {
            writing = true
            writer.schedule(::drain, if (motion) 16L else 0L, TimeUnit.MILLISECONDS)
        }
    }

    @Synchronized fun release() {
        queue.clear()
        send(event("release"))
    }

    @Synchronized private fun next(): JSONObject? {
        val message = queue.removeFirstOrNull()
        if (message == null) writing = false
        if (message?.has("dx") == true) {
            val x = message.getDouble("dx")
            val y = message.getDouble("dy")
            val dx = x.coerceIn(-4000.0, 4000.0)
            val dy = y.coerceIn(-4000.0, 4000.0)
            if (x != dx || y != dy) queue.addFirst(event(message.getString("kind")).put("dx", x-dx).put("dy", y-dy))
            message.put("dx", dx).put("dy", dy)
        }
        return message
    }

    private fun drain() {
        try {
            while (true) write((next() ?: return).toString())
        } catch (_: nexus.android.core.NexusException) {
            synchronized(this) {
                writing = false
                queue.clear()
            }
            main.post { onFailure() }
        }
    }
}
