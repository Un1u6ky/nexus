package nexus.android.files

/**
 * Prompts that wait for an answer: incoming files and pairing requests. One shows at a time; the next comes up
 * once it is answered or withdrawn. Before, a second prompt took the place of the first, which then waited
 * unanswered until the other computer gave up.
 */
class PromptLine<K, T>(private val keyOf: (T) -> K) {
    var shown: T? = null
        private set
    private val waiting = ArrayList<T>()

    val waitingCount: Int get() = waiting.size

    /** Adds a prompt. One already in the line under the same key is replaced, so a repeat keeps its place. */
    fun add(prompt: T) {
        val key = keyOf(prompt)
        val current = shown
        if (current != null && keyOf(current) == key) {
            shown = prompt
            return
        }
        val index = waiting.indexOfFirst { keyOf(it) == key }
        when {
            index >= 0 -> waiting[index] = prompt
            current == null -> shown = prompt
            else -> waiting.add(prompt)
        }
    }

    /** The prompt is answered or withdrawn. If it was the one on screen, the next one shows. */
    fun drop(key: K) {
        waiting.removeAll { keyOf(it) == key }
        val current = shown
        if (current != null && keyOf(current) == key) {
            shown = if (waiting.isEmpty()) null else waiting.removeAt(0)
        }
    }

    fun holds(key: K): Boolean {
        val current = shown
        return (current != null && keyOf(current) == key) || waiting.any { keyOf(it) == key }
    }
}

/**
 * Only files another app hands over through a content URI. A file:// path would be opened with Nexus's own
 * rights, so any app could have shared Nexus's private files, identity.json among them, into the Send window.
 */
object SharedFiles {
    fun accepts(scheme: String?): Boolean = scheme.equals("content", ignoreCase = true)
}
