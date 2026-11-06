package nexus.android.files

import android.app.DownloadManager
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract

/** One received item after the copy out of Nexus. uri is null when Android gave no single item to point at. */
data class SavedItem(val uri: Uri?, val mime: String, val folder: Boolean)

/** The folder a received transfer went to, shown in the Files app. */
class SavedCopy private constructor(private val folder: Uri?) {
    val label: String get() = LABEL

    /** Files at that folder. Downloads when the folder cannot be pointed at. */
    fun intent(): Intent = folder?.let { Intent(Intent.ACTION_VIEW).setDataAndType(it, DocumentsContract.Document.MIME_TYPE_DIR) } ?: downloads()

    companion object {
        const val LABEL = "Show in folder"
        private const val STORAGE = "com.android.externalstorage.documents"

        fun downloads(): Intent = Intent(DownloadManager.ACTION_VIEW_DOWNLOADS)

        /** The Files document id of a folder on the phone's own storage, from its relative path such as Download/Nexus/. */
        fun storageId(relative: String): String = "primary:" + relative.trim('/')

        /** Received items go to the chosen folder, or to Download/Nexus. */
        fun of(items: List<SavedItem>, tree: Uri?, relative: String): SavedCopy? {
            if (items.isEmpty()) return null
            val folder = if (tree != null) {
                DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
            } else {
                DocumentsContract.buildDocumentUri(STORAGE, storageId(relative))
            }
            return SavedCopy(folder)
        }
    }
}
