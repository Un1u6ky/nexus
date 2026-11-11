package nexus.android.clipboard

import java.io.File
import java.util.UUID

/**
 * The last copies that went through Nexus, newest first: ten, as on the Mac, Windows, the iPhone, and Linux.
 * They are kept in a folder so the list is still there the next time Nexus opens.
 */
object ClipboardHistory {
    const val LIMIT = 10

    /** Puts a copy on top. A repeat of the newest copy changes nothing. */
    fun add(history: List<ClipboardItem>, item: ClipboardItem): List<ClipboardItem> {
        if (history.firstOrNull()?.let { same(it, item) } == true) return history
        return (listOf(item) + history).take(LIMIT)
    }

    private fun same(a: ClipboardItem, b: ClipboardItem): Boolean {
        val left = a.image
        val right = b.image
        if (left != null || right != null) return left != null && right != null && left.contentEquals(right)
        return a.text == b.text
    }

    /** Writes the copies as 0.txt or 0.img, 1.txt or 1.img, and so on, and removes what is no longer in the list. */
    fun save(folder: File, history: List<ClipboardItem>) {
        folder.mkdirs()
        val keep = mutableSetOf<String>()
        history.take(LIMIT).forEachIndexed { index, item ->
            val image = item.image
            val text = item.text
            val name = if (image != null) "$index.img" else "$index.txt"
            runCatching {
                val part = File(folder, "$name.part")
                if (image != null) part.writeBytes(image) else part.writeText(text.orEmpty())
                val file = File(folder, name)
                file.delete()
                if (part.renameTo(file)) keep += name
            }
        }
        folder.listFiles()?.forEach { if (it.name !in keep) it.delete() }
    }

    fun load(folder: File): List<ClipboardItem> = (0 until LIMIT).mapNotNull { index ->
        val image = File(folder, "$index.img")
        val text = File(folder, "$index.txt")
        runCatching {
            when {
                image.isFile && image.length() > 0 -> ClipboardItem(UUID.randomUUID(), null, image.readBytes())
                text.isFile && text.length() > 0 -> ClipboardItem(UUID.randomUUID(), text.readText(), null)
                else -> null
            }
        }.getOrNull()
    }
}
