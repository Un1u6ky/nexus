package nexus.android.clipboard

import java.io.File
import java.util.Properties
import java.util.UUID

class ClipboardItem(
    val id: UUID,
    val text: String?,
    val image: ByteArray?,
    val source: String? = null,
    val time: Long? = null,
)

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
        if (a.source != b.source) return false
        val left = a.image
        val right = b.image
        if (left != null || right != null) return left != null && right != null && left.contentEquals(right)
        return a.text == b.text
    }

    fun save(folder: File, history: List<ClipboardItem>) {
        runCatching {
            folder.mkdirs()
            val index = Properties()
            val keep = mutableSetOf("index.properties")
            history.take(LIMIT).forEachIndexed { position, item ->
                val image = item.image
                val name = item.id.toString() + if (image != null) ".img" else ".txt"
                val file = File(folder, name)
                if (!file.isFile) {
                    val part = File(folder, "$name.part")
                    if (image != null) part.writeBytes(image) else part.writeText(item.text.orEmpty())
                    check(part.renameTo(file))
                }
                keep += name
                index.setProperty("$position.file", name)
                item.source?.let { index.setProperty("$position.source", it) }
                item.time?.let { index.setProperty("$position.time", it.toString()) }
            }
            val part = File(folder, "index.properties.part")
            part.outputStream().use { index.store(it, null) }
            check(part.renameTo(File(folder, "index.properties")))
            folder.listFiles()?.forEach { if (it.name !in keep) it.delete() }
        }
    }

    fun load(folder: File): List<ClipboardItem> {
        val file = File(folder, "index.properties")
        if (!file.isFile) return loadLegacy(folder)
        val index = runCatching { Properties().apply { file.inputStream().use { load(it) } } }
            .getOrElse { return emptyList() }
        return (0 until LIMIT).mapNotNull { position ->
            val name = index.getProperty("$position.file") ?: return@mapNotNull null
            if (File(name).name != name) return@mapNotNull null
            runCatching {
                val id = UUID.fromString(name.substringBeforeLast('.'))
                val source = index.getProperty("$position.source")
                val time = index.getProperty("$position.time")?.toLongOrNull()
                val content = File(folder, name)
                when (content.extension) {
                    "img" -> ClipboardItem(id, null, content.readBytes(), source, time)
                    "txt" -> ClipboardItem(id, content.readText(), null, source, time)
                    else -> null
                }
            }.getOrNull()
        }
    }

    private fun loadLegacy(folder: File): List<ClipboardItem> = (0 until LIMIT).mapNotNull { index ->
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
