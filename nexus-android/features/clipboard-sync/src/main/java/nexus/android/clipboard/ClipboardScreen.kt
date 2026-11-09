package nexus.android.clipboard

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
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
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material.icons.outlined.TextSnippet
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.util.UUID
import nexus.android.core.L
import nexus.android.ui.Banner
import nexus.android.ui.Group
import nexus.android.ui.ItemRow
import nexus.android.ui.Note
import nexus.android.ui.Page
import nexus.android.ui.SectionTitle
import nexus.android.ui.ToggleRow

class ClipboardItem(val id: UUID, val text: String?, val image: ByteArray?)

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
        item { SectionTitle(L.t("Recent")) }
        if (history.isEmpty()) {
            item { Note(L.t("Nothing copied yet.")) }
        } else {
            item {
                Group(history.size) { index ->
                    val entry = history[index]
                    val image = entry.image
                    ItemRow(
                        title = entry.text?.lineSequence()?.take(3)?.joinToString("\n") ?: L.t("Photo"),
                        icon = if (image != null) Icons.Filled.Image else Icons.Outlined.TextSnippet,
                        leading = if (image != null) ({ Thumbnail(entry.id, image) }) else null,
                        trailing = {
                            IconButton(onClick = { onCopy(entry.id) }) { Icon(Icons.Filled.ContentCopy, contentDescription = L.t("Copy")) }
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
