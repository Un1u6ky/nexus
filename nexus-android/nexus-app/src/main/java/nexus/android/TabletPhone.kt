package nexus.android

import android.graphics.BitmapFactory
import android.util.Base64
import androidx.compose.foundation.Image
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.PhoneAndroid
import androidx.compose.material.icons.filled.Photo
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import nexus.android.core.Calls
import nexus.android.core.FeatureName
import nexus.android.core.FeatureWire
import nexus.android.core.L
import nexus.android.core.NexusDevice
import nexus.android.ui.Card
import nexus.android.ui.Empty
import nexus.android.ui.Note
import nexus.android.ui.Page
import nexus.android.ui.SectionTitle
import nexus.android.ui.ToggleRow
import nexus.android.notifications.OneTimeCode
import org.json.JSONArray
import org.json.JSONObject
import java.text.DateFormat
import java.util.Date
import java.util.UUID

internal data class PhoneNotice(val peer: UUID, val sender: String, val id: String, val app: String, val title: String,
    val body: String, val time: Long, val replyable: Boolean, val entryId: UUID = UUID.randomUUID()) {
    val code: String? get() = OneTimeCode.find("$title $body")
}
internal data class TabletDial(val peer: UUID, val number: String, val name: String?)

/** The replies are scoped to the selected trusted phone, feature and request id. */
internal class PhoneWorkspace {
    var notices by mutableStateOf(listOf<PhoneNotice>())
        private set
    var notificationError by mutableStateOf<String?>(null)
        private set
    var calls by mutableStateOf(listOf<TabletDial>())
        private set
    var phone by mutableStateOf<UUID?>(null)
    var dataPeer by mutableStateOf<UUID?>(null)
        private set
    var dataFeature by mutableStateOf(FeatureName.PHOTOS)
        private set
    var request by mutableStateOf<String?>(null)
        private set
    var entries by mutableStateOf(listOf<JSONObject>())
        private set
    var total by mutableStateOf(0)
        private set
    var status by mutableStateOf<String?>(null)
        private set
    var thumbs by mutableStateOf(mapOf<String, ImageBitmap>())
        private set
    private val thumbnailRequests = mutableMapOf<String, String>()
    private var offset = 0
    private val received = mutableSetOf<String>()

    fun recordCall(peer: UUID, number: String, name: String?) {
        calls = (listOf(TabletDial(peer, number, name)) + calls).take(100)
    }

    fun receiveNotification(peer: UUID, sender: String, json: String): PhoneNotice? {
        val body = FeatureWire.parse(json) ?: return null
        if (body.optString("kind") == "error") {
            notificationError = body.optString("reason").takeIf { it.isNotBlank() }
            return null
        }
        val id = body.optString("id").takeIf { it.isNotBlank() } ?: return null
        val previous = notices.firstOrNull { it.peer == peer && it.id == id }
        if (body.optString("kind") == "dismiss") {
            notices = notices.map { if (it.peer == peer && it.id == id) it.copy(replyable = false) else it }
            return null
        }
        if (body.optString("kind") != "post") return null
        val notice = PhoneNotice(peer, sender, id, body.optString("app"), body.optString("title"), body.optString("body"),
            body.optLong("time"), body.optBoolean("reply"))
        if (previous != null && previous.title == notice.title && previous.body == notice.body) {
            notices = notices.map { if (it.entryId == previous.entryId) notice.copy(entryId = previous.entryId) else it }
            return null
        }
        notices = (listOf(notice) + notices.map { if (it.peer == peer && it.id == id) it.copy(replyable = false) else it }).take(100)
        return notice
    }

    fun clearNotices() {
        notices = emptyList()
    }
    fun clearNotices(peer: UUID) {
        notices = notices.filterNot { it.peer == peer }
    }
    fun removePeer(peer: UUID) {
        clearNotices(peer)
        calls = calls.filterNot { it.peer == peer }
        if (dataPeer == peer) reset(null, dataFeature)
    }

    private fun reset(peer: UUID?, feature: String) {
        dataPeer = peer
        dataFeature = feature
        entries = emptyList()
        thumbs = emptyMap()
        thumbnailRequests.clear()
        total = 0
        request = null
        status = null
    }

    fun reload(hub: FeatureHub, peer: UUID?, feature: String) {
        reset(peer, feature)
        loadMore(hub)
    }

    fun loadMore(hub: FeatureHub) {
        val peer = dataPeer ?: return
        if (request != null) return
        val id = FeatureWire.requestId()
        offset = entries.size
        received.clear()
        val body = FeatureWire.body(dataFeature, "list").put("requestId", id)
        if (dataFeature == FeatureName.CALENDAR) {
            val now = FeatureWire.now()
            body.put("from", now).put("to", now + 14 * 86400)
        } else body.put("offset", offset).put("limit", 40)
        status = null
        request = id
        if (!hub.sendPhone(body.toString(), peer)) fail("The phone is not available for this action.")
    }

    fun timedOut(id: String) {
        if (request == id) fail("The phone did not answer. Open Nexus on the phone and keep it on screen.")
    }

    private fun fail(reason: String) {
        request = null
        status = reason
    }

    fun receiveData(peer: UUID, feature: String, json: String) {
        if (peer != dataPeer || feature != dataFeature) return
        val body = FeatureWire.parse(json) ?: return
        val id = body.optString("requestId")
        if (body.optString("kind") == "thumb" && feature == FeatureName.PHOTOS) {
            val photo = body.optString("id")
            if (thumbnailRequests[photo] != id) return
            thumbnailRequests.remove(photo)
            val image = runCatching {
                val bytes = Base64.decode(body.optString("jpeg"), Base64.DEFAULT)
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
            }.getOrNull() ?: return
            thumbs = thumbs + (photo to image)
            return
        }
        if (id != request) return
        when (body.optString("kind")) {
            "error" -> fail(when (body.optString("reason")) {
                "disabled", "denied" -> "Allow access to this data in Nexus on the phone."
                else -> body.optString("reason")
            })
            "items" -> {
                val items = body.optJSONArray("items") ?: return
                val next = (0 until items.length()).mapNotNull { items.optJSONObject(it) }
                total = body.optInt("total", next.size)
                received.addAll(next.map { it.optString("id") })
                entries = (entries + next).distinctBy { it.optString("id") }
                val expected = if (feature == FeatureName.CALENDAR) total else minOf(40, (total - offset).coerceAtLeast(0))
                if (received.size >= expected) request = null
            }
        }
    }

    fun thumbnail(hub: FeatureHub, id: String) {
        val peer = dataPeer ?: return
        if (id in thumbs || id in thumbnailRequests) return
        val requestId = FeatureWire.requestId()
        if (hub.sendPhone(FeatureWire.body(FeatureName.PHOTOS, "thumbs").put("requestId", requestId)
                .put("ids", JSONArray(listOf(id))).toString(), peer)) thumbnailRequests[id] = requestId
    }

    fun download(hub: FeatureHub, selected: Set<String>) {
        val peer = dataPeer ?: return
        selected.chunked(60).forEach { ids ->
            hub.sendPhone(FeatureWire.body(FeatureName.PHOTOS, "fetch").put("requestId", FeatureWire.requestId()).put("ids", JSONArray(ids)).toString(), peer)
        }
        status = "Requested files will arrive in the save folder."
    }
}

@Composable
private fun PhonePicker(phones: List<NexusDevice>, selection: UUID?, onSelect: (UUID) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val phone = phones.firstOrNull { it.id == selection } ?: phones.firstOrNull()
    if (phone == null) {
        Empty(Icons.Filled.PhoneAndroid, L.t("No trusted phones online"))
        return
    }
    Card {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(L.t("Phone"), style = MaterialTheme.typography.titleMedium)
            Box(Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) {
                TextButton(onClick = { open = true }) {
                    Text(phone.name, Modifier.weight(1f, fill = false), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Icon(Icons.Filled.ArrowDropDown, contentDescription = null)
                }
                DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                    phones.forEach { item -> DropdownMenuItem(text = { Text(item.name) }, onClick = { open = false; onSelect(item.id) }) }
                }
            }
        }
    }
}

@Composable
internal fun TabletNotifications(hub: FeatureHub) {
    val workspace = hub.phoneWorkspace
    val notices = workspace.notices
    Page {
        item {
            Card {
                ToggleRow(L.t("Show notifications from other devices"), null, hub.notificationBanners, onChange = hub::setNotificationBanners)
                ToggleRow(L.t("Copy codes at once"), null, hub.copyNotificationCodes, onChange = hub::setCopyNotificationCodes)
            }
        }
        workspace.notificationError?.let { error -> item { Note(L.t(error)) } }
        if (notices.isEmpty()) item {
            Empty(Icons.Filled.PhoneAndroid, L.t("No notifications yet."), L.t("Enable notification sharing in Nexus on your phone."))
        } else {
            item { TextButton(onClick = workspace::clearNotices) { Text(L.t("Clear")) } }
            items(notices.size, key = { index -> notices[index].entryId.toString() }) { index ->
                val notice = notices[index]
                var reply by rememberSaveable(notice.entryId) { mutableStateOf("") }
                Card {
                    Text("${notice.sender} · ${notice.app}")
                    SectionTitle(notice.title)
                    if (notice.body.isNotEmpty()) Text(notice.body)
                    Text(DateFormat.getDateTimeInstance().format(Date(notice.time * 1000)))
                    notice.code?.let { code -> TextButton(onClick = { hub.copyCode(code) }) { Text(L.f("Copy %@", code)) } }
                    if (notice.replyable) {
                        OutlinedTextField(reply, { reply = it }, label = { Text(L.t("Reply")) }, modifier = Modifier.fillMaxWidth())
                        Button(enabled = reply.isNotBlank() && hub.mobilePeers(FeatureName.NOTIFICATIONS).any { it.id == notice.peer }, onClick = {
                            if (hub.sendPhone(FeatureWire.body(FeatureName.NOTIFICATIONS, "reply").put("id", notice.id)
                                    .put("text", FeatureWire.cut(reply.trim(), 4096)).toString(), notice.peer)) reply = ""
                        }) { Text(L.t("Reply")) }
                    }
                }
            }
        }
    }
}

@Composable
internal fun TabletCalls(hub: FeatureHub) {
    val workspace = hub.phoneWorkspace
    val dialPeers = hub.mobilePeers(FeatureName.CALLS)
    val messagePeers = hub.mobilePeers(FeatureName.MESSAGES)
    val phones = (dialPeers + messagePeers).distinctBy { it.id }.sortedBy { it.name.lowercase() }
    val peer = phones.firstOrNull { it.id == workspace.phone } ?: phones.firstOrNull()
    var number by rememberSaveable { mutableStateOf("") }
    var recipients by rememberSaveable { mutableStateOf("") }
    var message by rememberSaveable { mutableStateOf("") }
    var status by remember { mutableStateOf<String?>(null) }
    val canDial = dialPeers.any { it.id == peer?.id }
    val canMessage = messagePeers.any { it.id == peer?.id }
    Page {
        item { PhonePicker(phones, peer?.id) { workspace.phone = it } }
        if (peer != null) {
            item {
                SectionTitle(L.t("Call from the phone"))
                Card {
                    OutlinedTextField(number, { number = it }, label = { Text(L.t("Phone number")) }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Phone), modifier = Modifier.fillMaxWidth())
                    Button(enabled = canDial && Calls.clean(number) != null, onClick = {
                        if (hub.callPhone(peer.id, number)) status = "Call request sent to the phone."
                    }) { Text(L.t("Call on Phone")) }
                    Note(L.t("The call starts once you tap Call on the phone."))
                    workspace.calls.filter { it.peer == peer.id }.forEach { dial ->
                        TextButton(enabled = canDial, onClick = { hub.callPhone(peer.id, dial.number, dial.name) }) { Text(listOfNotNull(dial.name, dial.number).joinToString(" · ")) }
                    }
                }
                SectionTitle(L.t("Message from the phone"))
                Card {
                    OutlinedTextField(recipients, { recipients = it }, label = { Text(L.t("To")) }, modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(message, { message = it }, label = { Text(L.t("Message")) }, minLines = 3, modifier = Modifier.fillMaxWidth())
                    Button(enabled = canMessage && (recipients.isNotBlank() || message.isNotBlank()), onClick = {
                        val to = recipients.split(',').map { it.trim() }.filter { it.isNotEmpty() }.take(20)
                        val json = FeatureWire.body(FeatureName.MESSAGES, "compose").put("recipients", JSONArray(to)).put("body", FeatureWire.cut(message, 4096)).toString()
                        if (hub.sendPhone(json, peer.id)) status = "Message request sent to the phone."
                    }) { Text(L.t("Write on Phone")) }
                    Note(L.t("The message opens on the phone. Tap Send there."))
                }
                status?.let { Note(L.t(it)) }
            }
        }
    }
}

private val dataKinds = listOf(FeatureName.PHOTOS to "Photos", FeatureName.CONTACTS to "Contacts", FeatureName.CALENDAR to "Calendar")

@Composable
internal fun TabletPhoneData(hub: FeatureHub) {
    val workspace = hub.phoneWorkspace
    var feature by rememberSaveable { mutableStateOf(workspace.dataFeature) }
    val phones = hub.mobilePeers(feature)
    val peer = phones.firstOrNull { it.id == workspace.phone } ?: phones.firstOrNull()
    var selected by remember(feature, peer?.id) { mutableStateOf(setOf<String>()) }
    var search by remember(feature, peer?.id) { mutableStateOf("") }
    LaunchedEffect(peer?.id, feature) { workspace.reload(hub, peer?.id, feature) }
    LaunchedEffect(workspace.request) {
        val request = workspace.request ?: return@LaunchedEffect
        delay(8000)
        workspace.timedOut(request)
    }
    val entries = workspace.entries.takeIf { workspace.dataPeer == peer?.id && workspace.dataFeature == feature }.orEmpty()
    val rows = if (feature == FeatureName.CONTACTS && search.isNotBlank()) entries.filter { it.toString().contains(search, ignoreCase = true) } else entries
    val showPhotos = feature == FeatureName.PHOTOS
    Column(Modifier.fillMaxWidth()) {
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
            dataKinds.forEachIndexed { index, (kind, label) ->
                SegmentedButton(selected = feature == kind, onClick = { feature = kind }, shape = SegmentedButtonDefaults.itemShape(index, dataKinds.size), icon = {}) { Text(L.t(label)) }
            }
        }
        LazyVerticalGrid(
            columns = if (showPhotos) GridCells.Adaptive(112.dp) else GridCells.Fixed(1),
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            item(span = { GridItemSpan(maxLineSpan) }) { PhonePicker(phones, peer?.id) { workspace.phone = it } }
            if (peer != null) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                            TextButton(onClick = {
                                selected = emptySet()
                                workspace.reload(hub, peer.id, feature)
                            }, enabled = workspace.request == null) { Text(L.t("Refresh")) }
                            if (showPhotos) Button(enabled = selected.isNotEmpty(), onClick = {
                                workspace.download(hub, selected)
                                selected = emptySet()
                            }) { Text(L.t("Download")) }
                            if (workspace.request != null) CircularProgressIndicator(Modifier.size(24.dp))
                        }
                        workspace.status?.let { Note(L.t(it)) }
                        if (feature == FeatureName.CONTACTS) {
                            OutlinedTextField(search, { search = it }, label = { Text(L.t("Search")) }, modifier = Modifier.fillMaxWidth())
                        }
                    }
                }
                items(rows, key = { it.optString("id") }) { item ->
                    val id = item.optString("id")
                    if (showPhotos) {
                        LaunchedEffect(peer.id, id) { workspace.thumbnail(hub, id) }
                        PhonePhotoTile(item, workspace.thumbs[id], id in selected) { checked ->
                            selected = if (checked) selected + id else selected - id
                        }
                    } else Card {
                        when (feature) {
                            FeatureName.CONTACTS -> {
                                SectionTitle(item.optString("name"))
                                if (item.optString("org").isNotBlank()) Text(item.optString("org"))
                                val numbers = item.optJSONArray("phones") ?: JSONArray()
                                for (n in 0 until numbers.length()) {
                                    val number = numbers.optJSONObject(n)?.optString("value").orEmpty()
                                    Row(verticalAlignment = Alignment.CenterVertically) {
                                        Text(number, modifier = Modifier.weight(1f))
                                        TextButton(enabled = Calls.clean(number) != null && hub.mobilePeers(FeatureName.CALLS).any { it.id == peer.id }, onClick = { hub.callPhone(peer.id, number, item.optString("name")) }) { Text(L.t("Call")) }
                                    }
                                }
                                val emails = item.optJSONArray("emails") ?: JSONArray()
                                for (n in 0 until emails.length()) Text(emails.optJSONObject(n)?.optString("value").orEmpty())
                            }
                            FeatureName.CALENDAR -> {
                                SectionTitle(item.optString("title").ifBlank { L.t("Untitled") })
                                Text(DateFormat.getDateTimeInstance().format(Date(item.optLong("start") * 1000)))
                                if (item.optBoolean("allDay")) Text(L.t("All day"))
                                listOf("location", "calendar").map { item.optString(it) }.filter { it.isNotBlank() }.forEach { Text(it) }
                            }
                        }
                    }
                }
                if (workspace.request == null && entries.isEmpty()) item(span = { GridItemSpan(maxLineSpan) }) {
                    Note(L.t(when (feature) { FeatureName.PHOTOS -> "The phone has no photos to show."; FeatureName.CONTACTS -> "No contacts yet"; else -> "No events" }))
                }
                if (feature != FeatureName.CALENDAR && entries.size < workspace.total) item(span = { GridItemSpan(maxLineSpan) }) {
                    TextButton(onClick = { workspace.loadMore(hub) }, enabled = workspace.request == null) { Text(L.t("Load more")) }
                }
            }
        }
    }
}

@Composable
private fun PhonePhotoTile(item: JSONObject, thumbnail: ImageBitmap?, selected: Boolean, onSelect: (Boolean) -> Unit) {
    val video = item.optString("kind") == "video"
    val kind = L.t(if (video) "Video" else "Photo")
    val date = DateFormat.getDateInstance().format(Date(item.optLong("created") * 1000))
    val shape = MaterialTheme.shapes.medium
    val colors = MaterialTheme.colorScheme
    Surface(
        modifier = Modifier.aspectRatio(1f).clip(shape)
            .toggleable(value = selected, role = Role.Checkbox, onValueChange = onSelect)
            .semantics { contentDescription = "$kind, $date" },
        shape = shape,
        color = colors.surfaceContainerHigh,
    ) {
        Box(Modifier.fillMaxSize()) {
            if (thumbnail != null) {
                Image(thumbnail, contentDescription = null, modifier = Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            } else {
                Icon(Icons.Filled.Photo, contentDescription = null, modifier = Modifier.align(Alignment.Center), tint = colors.onSurfaceVariant)
            }
            if (video) {
                Surface(
                    modifier = Modifier.align(Alignment.BottomStart).padding(8.dp).size(24.dp),
                    shape = CircleShape,
                    color = Color.Black.copy(alpha = 0.6f),
                ) {
                    Icon(Icons.Filled.PlayArrow, contentDescription = null, tint = Color.White, modifier = Modifier.padding(4.dp))
                }
            }
            Surface(
                modifier = Modifier.align(Alignment.TopEnd).padding(8.dp).size(24.dp)
                    .border(1.5.dp, if (selected) colors.primary else Color.White, CircleShape),
                shape = CircleShape,
                color = if (selected) colors.primary else Color.Black.copy(alpha = 0.48f),
            ) {
                if (selected) Icon(Icons.Filled.Check, contentDescription = null, tint = colors.onPrimary, modifier = Modifier.padding(4.dp))
            }
        }
    }
}
