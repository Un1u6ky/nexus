package nexus.android.clipboard

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.remember
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import nexus.android.ui.IconBadge
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material.icons.outlined.TextSnippet
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.text.DateFormat
import java.util.Date
import java.util.UUID
import nexus.android.core.L
import nexus.android.ui.Banner
import nexus.android.ui.Group
import nexus.android.ui.ItemRow
import nexus.android.ui.Note
import nexus.android.ui.Page
import nexus.android.ui.SectionTitle
import nexus.android.ui.ToggleRow



@Composable
fun ClipboardScreen(
    enabled: Boolean,
    onEnabled: (Boolean) -> Unit,
    peerNames: List<String>,
    status: String?,
    history: List<ClipboardItem>,
    footer: String,
    onPaste: () -> Unit,
    onCopy: (UUID) -> Unit,
    onDelete: (UUID) -> Unit,
    onClear: () -> Unit,
) {
    Page {
        item {
            Group(1) { ToggleRow(L.t("Sync clipboard"), peerNames.joinToString(", ").ifBlank { null }, enabled, icon = Icons.Filled.Sync, onChange = onEnabled) }
        }
        item {
            Button(onClick = onPaste, enabled = enabled && peerNames.isNotEmpty(), modifier = Modifier.fillMaxWidth().height(56.dp)) {
                Icon(Icons.Filled.ContentPaste, contentDescription = null)
                Text(L.t("Paste"), modifier = Modifier.padding(start = 8.dp))
            }
        }
        item { Note(footer) }
        item { Banner(status) }
        item {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                SectionTitle(L.t("Recent"))
                if (history.isNotEmpty()) TextButton(onClick = onClear) { Text(L.t("Clear all")) }
            }
        }
        if (history.isEmpty()) {
            item { Note(L.t("Nothing copied yet.")) }
        } else {
            item {
                Group(history.size) { index ->
                    val entry = history[index]
                    val image = entry.image
                    ItemRow(
                        title = entry.text?.lineSequence()?.take(3)?.joinToString("\n") ?: L.t("Photo"),
                        detail = listOfNotNull(entry.source, entry.time?.let {
                            DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(it))
                        }).joinToString(" · ").ifEmpty { null },
                        icon = if (image != null) Icons.Filled.Image else Icons.Outlined.TextSnippet,
                        leading = if (image != null) ({ Thumbnail(entry.id, image) }) else null,
                        trailing = {
                            Row {
                                IconButton(onClick = { onCopy(entry.id) }) { Icon(Icons.Filled.ContentCopy, contentDescription = L.t("Copy")) }
                                IconButton(onClick = { onDelete(entry.id) }) { Icon(Icons.Filled.Delete, contentDescription = L.t("Delete")) }
                            }
                        },
                    )
                }
            }
        }
    }
}

/** A small square picture of a copied photo. It is decoded once, scaled down, and kept with the item. */
@Composable
private fun Thumbnail(id: UUID, bytes: ByteArray) {
    val picture = remember(id) { thumbnail(bytes, 160)?.asImageBitmap() }
    if (picture == null) {
        IconBadge(Icons.Filled.Image)
        return
    }
    Image(
        bitmap = picture,
        contentDescription = L.t("Photo"),
        contentScale = ContentScale.Crop,
        modifier = Modifier.size(56.dp).clip(MaterialTheme.shapes.medium),
    )
}

/** Reads only as much of the photo as a thumbnail needs, so a large copy does not fill the memory. */
fun thumbnail(bytes: ByteArray, size: Int): Bitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
    val options = BitmapFactory.Options().apply { inSampleSize = sampleSize(bounds.outWidth, bounds.outHeight, size) }
    return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
}

/** The largest power of two that keeps the short side at least size pixels. */
fun sampleSize(width: Int, height: Int, size: Int): Int {
    var sample = 1
    while (minOf(width, height) / (sample * 2) >= size) sample *= 2
    return sample
}

/**
 * Whether a copied item is a photo. Android hands over any copied file as a content address; only a picture
 * goes through the clipboard, by its type or, when the app gave none, by the first bytes of PNG, JPEG, GIF, or WebP.
 */
fun isPhoto(mime: String?, head: ByteArray?): Boolean {
    if (mime != null && mime != "application/octet-stream" && !mime.endsWith("/*")) return mime.startsWith("image/")
    if (head == null || head.size < 12) return false
    fun starts(vararg bytes: Int) = bytes.indices.all { head[it] == bytes[it].toByte() }
    return starts(0x89, 0x50, 0x4E, 0x47) || starts(0xFF, 0xD8, 0xFF) || starts(0x47, 0x49, 0x46, 0x38) ||
        (starts(0x52, 0x49, 0x46, 0x46) && head[8] == 0x57.toByte() && head[9] == 0x45.toByte() && head[10] == 0x42.toByte() && head[11] == 0x50.toByte())
}
