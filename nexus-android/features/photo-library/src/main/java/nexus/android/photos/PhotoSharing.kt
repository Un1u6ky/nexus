package nexus.android.photos

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.util.Base64
import android.util.Size
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors
import nexus.android.core.FeatureName
import nexus.android.core.FeaturePaging
import nexus.android.core.FeatureWire
import nexus.android.core.IdsRequest
import nexus.android.core.ListRequest
import org.json.JSONObject

/** The rules that do not need a phone: what kind an item is, and how small a thumbnail must get. */
object PhotoRules {
    const val MAX_THUMB = 40_000
    val qualities = listOf(70, 50, 35)

    fun kind(mime: String?): String = if (mime?.startsWith("video/") == true) "video" else "photo"

    /**
     * The file name a fetched photo goes out under. Two photos of one request often share a name (image.jpg,
     * a messenger's IMG_0001.jpg): the second used to overwrite the first while it was still being sent, and the
     * computer got the wrong photo or a checksum error. A name already taken becomes image-copy.jpg, then
     * image-copy-2.jpg.
     */
    fun fileName(name: String?, id: String, taken: Set<String>): String {
        val base = name?.replace('/', '_')?.trim()?.takeIf { it.isNotEmpty() && it != "." && it != ".." } ?: "photo-$id"
        if (base !in taken) return base
        val dot = base.lastIndexOf('.').takeIf { it > 0 } ?: base.length
        val stem = base.substring(0, dot)
        val ext = base.substring(dot)
        var copy = 1
        while (true) {
            val candidate = if (copy == 1) "$stem-copy$ext" else "$stem-copy-$copy$ext"
            if (candidate !in taken) return candidate
            copy++
        }
    }

    fun item(id: Long, created: Long, mime: String?, width: Int, height: Int, durationMs: Long): JSONObject =
        JSONObject()
            .put("id", id.toString())
            .put("created", created.coerceAtLeast(0))
            .put("kind", kind(mime))
            .put("w", width.coerceAtLeast(0))
            .put("h", height.coerceAtLeast(0))
            .apply { if (kind(mime) == "video") put("duration", durationMs / 1000.0) }

    /** A JPEG under the limit: lower quality first, then a smaller picture. encode gets a scale and a quality. */
    fun fit(encode: (Float, Int) -> ByteArray?): ByteArray? {
        var scale = 1f
        repeat(4) {
            for (quality in qualities) {
                val bytes = encode(scale, quality) ?: return null
                if (bytes.size <= MAX_THUMB) return bytes
            }
            scale *= 0.7f
        }
        return null
    }
}

/**
 * Answers a trusted computer that browses this phone's photos and videos, when Photos is turned on under
 * Settings › Share from this phone and Android allowed reading them.
 */
class PhotoSharing(private val context: Context) {
    var reply: ((String, UUID) -> Unit)? = null
    /** Sends one original to the computer as an ordinary file transfer. */
    var sendFile: ((File, UUID) -> Unit)? = null
    private val work = Executors.newSingleThreadExecutor()

    companion object {
        fun permissions(): Array<String> = when {
            Build.VERSION.SDK_INT >= 33 -> arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO)
            else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }

        fun allowed(context: Context): Boolean {
            if (Build.VERSION.SDK_INT >= 34 &&
                context.checkSelfPermission("android.permission.READ_MEDIA_VISUAL_USER_SELECTED") == PackageManager.PERMISSION_GRANTED
            ) return true
            return permissions().any { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
        }

        private val collection: Uri = MediaStore.Files.getContentUri("external")
    }

    fun handle(json: String, kind: String, from: UUID, enabled: Boolean) {
        val requestId = FeatureWire.envelope(json)?.requestId
        if (!enabled) return fail("disabled", requestId, from)
        if (!allowed(context)) return fail("denied", requestId, from)
        work.execute {
            runCatching {
                when (kind) {
                    "list" -> ListRequest.decode(json)?.let { list(it, from) }
                    "thumbs" -> IdsRequest.decode(json)?.let { thumbs(it, from) }
                    "fetch" -> IdsRequest.decode(json)?.let { fetch(it, from) }
                    else -> Unit
                }
            }
        }
    }

    private fun fail(reason: String, requestId: String?, peer: UUID) {
        reply?.invoke(FeatureWire.error(FeatureName.PHOTOS, requestId, reason), peer)
    }

    private val mediaOnly = "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN (${MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE}, ${MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO})"

    private fun list(request: ListRequest, peer: UUID) {
        val projection = arrayOf(
            MediaStore.Files.FileColumns._ID,
            MediaStore.Files.FileColumns.DATE_ADDED,
            MediaStore.Files.FileColumns.MIME_TYPE,
            MediaStore.Files.FileColumns.WIDTH,
            MediaStore.Files.FileColumns.HEIGHT,
            MediaStore.Video.VideoColumns.DURATION,
        )
        val items = mutableListOf<JSONObject>()
        var total = 0
        context.contentResolver.query(collection, projection, mediaOnly, null, "${MediaStore.Files.FileColumns.DATE_ADDED} DESC")?.use { cursor ->
            total = cursor.count
            if (cursor.moveToPosition(request.offset)) {
                do {
                    items += PhotoRules.item(cursor.getLong(0), cursor.getLong(1), cursor.getString(2), cursor.getInt(3), cursor.getInt(4), cursor.getLong(5))
                } while (items.size < request.limit && cursor.moveToNext())
            }
        }
        var offset = request.offset.coerceAtMost(total)
        for (page in FeaturePaging.pages(items)) {
            val body = FeatureWire.body(FeatureName.PHOTOS, "items")
                .put("requestId", request.requestId)
                .put("total", total)
                .put("offset", offset)
                .put("items", FeaturePaging.array(page))
            offset += page.size
            reply?.invoke(body.toString(), peer)
        }
    }

    private fun uri(id: String, video: Boolean): Uri? {
        val number = id.toLongOrNull() ?: return null
        val base = if (video) MediaStore.Video.Media.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        return ContentUris.withAppendedId(base, number)
    }

    private fun mime(id: String): String? {
        val number = id.toLongOrNull() ?: return null
        return context.contentResolver.query(
            ContentUris.withAppendedId(collection, number),
            arrayOf(MediaStore.Files.FileColumns.MIME_TYPE, MediaStore.Files.FileColumns.DISPLAY_NAME),
            null,
            null,
            null,
        )?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
    }

    private fun thumbs(request: IdsRequest, peer: UUID) {
        for (id in request.ids) {
            val video = PhotoRules.kind(mime(id)) == "video"
            val uri = uri(id, video) ?: continue
            val bitmap = thumbnail(uri, id, video) ?: continue
            val jpeg = PhotoRules.fit { scale, quality ->
                val scaled = if (scale >= 1f) bitmap else Bitmap.createScaledBitmap(bitmap, (bitmap.width * scale).toInt().coerceAtLeast(1), (bitmap.height * scale).toInt().coerceAtLeast(1), true)
                ByteArrayOutputStream().use { out ->
                    if (scaled.compress(Bitmap.CompressFormat.JPEG, quality, out)) out.toByteArray() else null
                }
            } ?: continue
            val body = FeatureWire.body(FeatureName.PHOTOS, "thumb")
                .put("requestId", request.requestId)
                .put("id", id)
                .put("jpeg", Base64.encodeToString(jpeg, Base64.NO_WRAP))
            reply?.invoke(body.toString(), peer)
        }
    }

    @Suppress("DEPRECATION")
    private fun thumbnail(uri: Uri, id: String, video: Boolean): Bitmap? = runCatching {
        if (Build.VERSION.SDK_INT >= 29) {
            context.contentResolver.loadThumbnail(uri, Size(320, 320), null)
        } else if (video) {
            MediaStore.Video.Thumbnails.getThumbnail(context.contentResolver, id.toLong(), MediaStore.Video.Thumbnails.MINI_KIND, null)
        } else {
            MediaStore.Images.Thumbnails.getThumbnail(context.contentResolver, id.toLong(), MediaStore.Images.Thumbnails.MINI_KIND, null)
        }
    }.getOrNull()

    private fun fetch(request: IdsRequest, peer: UUID) {
        val folder = File(context.cacheDir, "photos-${request.requestId.filter { it.isLetterOrDigit() }}").apply { mkdirs() }
        val taken = HashSet<String>()
        for (id in request.ids) {
            val number = id.toLongOrNull() ?: continue
            val (mime, name) = context.contentResolver.query(
                ContentUris.withAppendedId(collection, number),
                arrayOf(MediaStore.Files.FileColumns.MIME_TYPE, MediaStore.Files.FileColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) to cursor.getString(1) else null } ?: continue
            val uri = uri(id, PhotoRules.kind(mime) == "video") ?: continue
            val target = File(folder, PhotoRules.fileName(name, id, taken).also { taken += it })
            val copied = runCatching {
                context.contentResolver.openInputStream(uri)?.use { input -> target.outputStream().use { input.copyTo(it) } } != null
            }.getOrDefault(false)
            if (copied) sendFile?.invoke(target, peer)
        }
    }
}
