package nexus.android.files

import java.util.UUID

/** One finished transfer for Recent transfers: what went from which device to which, and when. */
data class TransferRecord(
    val id: UUID,
    val file: String,
    val from: String,
    val to: String,
    val time: Long,
    val incoming: Boolean,
) {
    /** The other device: where a received file came from, or where a sent one went. */
    val peer: String get() = if (incoming) from else to
}

/** What a file is by its extension, for the tile in front of a recent transfer. */
enum class FileKind { PDF, IMAGE, VIDEO, AUDIO, ARCHIVE, DOCUMENT, APP, CODE, OTHER }

object FileKinds {
    fun of(name: String): FileKind = when (name.substringAfterLast('.', "").lowercase()) {
        "pdf" -> FileKind.PDF
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "dng", "raw" -> FileKind.IMAGE
        "mp4", "mov", "m4v", "mkv", "webm", "avi", "3gp" -> FileKind.VIDEO
        "mp3", "m4a", "aac", "wav", "flac", "ogg", "opus" -> FileKind.AUDIO
        "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz" -> FileKind.ARCHIVE
        "doc", "docx", "txt", "rtf", "odt", "pages", "xls", "xlsx", "csv", "ppt", "pptx", "key", "md" -> FileKind.DOCUMENT
        "ipa", "apk", "aab", "dmg", "pkg", "exe", "msi", "msix", "appimage", "deb", "rpm", "app" -> FileKind.APP
        "xml", "json", "html", "htm", "css", "js", "ts", "swift", "kt", "java", "py", "sh", "rs", "c", "cpp", "h", "hpp", "cs", "go", "yml", "yaml", "toml", "plist", "log" -> FileKind.CODE
        else -> FileKind.OTHER
    }
}

/** Recent transfers: newest first, at most [LIMIT], kept between launches as plain lines. */
object TransferHistory {
    const val LIMIT = 25
    /** How many the Files page shows before All. */
    const val SHOWN = 3

    fun add(records: List<TransferRecord>, record: TransferRecord): List<TransferRecord> =
        (listOf(record) + records.filter { it.id != record.id }).take(LIMIT)

    /** One record a line, its fields split by tabs. A tab or a line break in a name becomes a space. */
    fun encode(records: List<TransferRecord>): String = records.joinToString("\n") { record ->
        listOf(record.id.toString(), clean(record.file), clean(record.from), clean(record.to), record.time.toString(), if (record.incoming) "in" else "out")
            .joinToString("\t")
    }

    /** A line that does not read whole is skipped, so one bad line does not lose the rest. */
    fun decode(text: String?): List<TransferRecord> = text.orEmpty().lineSequence().mapNotNull { line ->
        val parts = line.split('\t')
        if (parts.size != 6) return@mapNotNull null
        val id = runCatching { UUID.fromString(parts[0]) }.getOrNull() ?: return@mapNotNull null
        val time = parts[4].toLongOrNull() ?: return@mapNotNull null
        TransferRecord(id, parts[1], parts[2], parts[3], time, parts[5] == "in")
    }.take(LIMIT).toList()

    private fun clean(text: String) = text.replace('\t', ' ').replace('\n', ' ').replace('\r', ' ')
}
