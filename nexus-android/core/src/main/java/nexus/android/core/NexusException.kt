package nexus.android.core

class NexusException(val status: Int, message: String) : Exception(message) {
    fun userMessage(): String = when (status) {
        1 -> "This feature is not available yet."
        2 -> "This device cannot do that."
        3 -> "Permission is required."
        4 -> sanitize(message, "That request was not valid.")
        6 -> "The other device stopped the transfer."
        else -> sanitize(message, "The transfer could not be completed.")
    }

    fun reconnect(): Boolean {
        if (status != 4 && status != 5) return false
        val text = message ?: ""
        return text.contains("not connected") || text.contains("session closed")
    }

    private fun sanitize(message: String?, fallback: String): String {
        var text = message ?: ""
        val prefix = "invalid argument: "
        if (text.lowercase().startsWith(prefix)) text = text.substring(prefix.length)
        val lower = text.lowercase()
        if (lower.contains("panic") || lower.contains("rust") || text.contains("/")) return fallback
        return text.ifEmpty { fallback }
    }
}
