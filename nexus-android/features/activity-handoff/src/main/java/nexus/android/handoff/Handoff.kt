package nexus.android.handoff

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.CallMade
import androidx.compose.material.icons.automirrored.filled.CallReceived
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.outlined.Link
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.io.File
import java.text.DateFormat
import java.util.Date
import java.util.UUID
import nexus.android.core.FeatureWire
import nexus.android.core.Handoff
import nexus.android.core.L
import nexus.android.ui.Banner
import nexus.android.ui.Card
import nexus.android.ui.Empty
import nexus.android.ui.Group
import nexus.android.ui.ItemRow
import nexus.android.ui.Note
import nexus.android.ui.Page
import nexus.android.ui.SectionTitle
import org.json.JSONArray
import org.json.JSONObject

/** A link or text that went to or came from a computer. */
data class HandoffRecord(val peer: String, val incoming: Boolean, val shown: String, val time: Long = System.currentTimeMillis(), val id: UUID = UUID.randomUUID())

/**
 * The last links and texts that went to or came from a computer, newest first: five, as on the iPhone, the Mac,
 * and Windows. They are kept in a file so the list is still there the next time Nexus opens.
 */
object HandoffHistory {
    const val LIMIT = 5

    fun add(history: List<HandoffRecord>, record: HandoffRecord): List<HandoffRecord> = (listOf(record) + history).take(LIMIT)

    fun encode(history: List<HandoffRecord>): String {
        val rows = JSONArray()
        history.take(LIMIT).forEach { record ->
            rows.put(JSONObject().put("peer", record.peer).put("incoming", record.incoming).put("shown", record.shown).put("time", record.time))
        }
        return rows.toString()
    }

    fun decode(json: String): List<HandoffRecord> = runCatching {
        val rows = JSONArray(json)
        (0 until rows.length()).mapNotNull { index ->
            val row = rows.optJSONObject(index) ?: return@mapNotNull null
            val shown = row.optString("shown")
            if (shown.isEmpty()) null else HandoffRecord(row.optString("peer"), row.optBoolean("incoming"), shown, row.optLong("time"))
        }.take(LIMIT)
    }.getOrDefault(emptyList())

    fun load(file: File): List<HandoffRecord> = runCatching { decode(file.readText()) }.getOrDefault(emptyList())

    fun save(file: File, history: List<HandoffRecord>) {
        runCatching {
            file.parentFile?.mkdirs()
            val part = File(file.path + ".part")
            part.writeText(encode(history))
            check(part.renameTo(file))
        }
    }
}

/** A trusted computer that takes links. */
data class HandoffPeer(val id: UUID, val name: String)

object HandoffIncoming {
    /** What a computer handed over: a link to open, or text for the clipboard. */
    sealed class Arrival {
        data class Link(val url: String) : Arrival()
        data class Text(val text: String) : Arrival()
    }

    fun decode(json: String): Arrival? {
        val body = FeatureWire.parse(json) ?: return null
        val url = body.optString("url")
        if (url.isNotEmpty()) {
            // The same links the phone sends: the web, mail, a number to call or text. Anything else (an app's own
            // scheme, intent:, content:) would open straight into another app, so it lands on the clipboard as text.
            val link = Handoff.link(url)
            return if (link != null && link == url.trim()) Arrival.Link(link) else Arrival.Text(url)
        }
        val text = body.optString("text")
        return if (text.isNotEmpty()) Arrival.Text(text) else null
    }

    /** The browser, mail, or dialer for a link from a computer. */
    fun open(url: String): Intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

    /** Text another app shared to Nexus, from the Share sheet. */
    fun shared(intent: Intent): String? {
        if (intent.action != Intent.ACTION_SEND || intent.type?.startsWith("text/") != true) return null
        return intent.getStringExtra(Intent.EXTRA_TEXT)?.takeIf { it.isNotBlank() }
    }
}

/** The Links page of the Share tab: open a link on a computer, or put text on its clipboard. */
@Composable
fun HandoffScreen(
    computers: List<HandoffPeer>,
    history: List<HandoffRecord>,
    draft: String,
    onDraft: (String) -> Unit,
    status: String?,
    onPaste: () -> Unit,
    onSend: (String, UUID) -> Unit,
    onOpen: (String) -> Unit,
    onCopy: (String) -> Unit,
    onDelete: (UUID) -> Unit,
    onClear: () -> Unit,
) {
    var target by rememberSaveable { mutableStateOf<String?>(null) }
    val chosen = computers.firstOrNull { it.id.toString() == target } ?: computers.firstOrNull()
    val format = remember { DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT) }
    Page {
        item { Banner(status) }
        if (computers.isEmpty()) {
            item { Empty(Icons.Outlined.Link, L.t("No trusted computer takes links yet."), L.t("A Mac, a Windows PC, or a Linux computer with Nexus open shows here.")) }
        } else {
            item { SectionTitle(L.t("Continue on a computer")) }
            item {
                Card {
                    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        computers.forEach { peer ->
                            FilterChip(selected = peer.id == chosen?.id, onClick = { target = peer.id.toString() }, label = { Text(peer.name) })
                        }
                    }
                    OutlinedTextField(
                        value = draft,
                        onValueChange = onDraft,
                        label = { Text(L.t("Link or text")) },
                        maxLines = 5,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        TextButton(onClick = onPaste) {
                            Icon(Icons.Filled.ContentPaste, contentDescription = null)
                            Text(L.t("Paste"), modifier = Modifier.padding(start = 8.dp))
                        }
                        Button(onClick = { chosen?.let { onSend(draft, it.id) } }, enabled = chosen != null && draft.isNotBlank()) {
                            Icon(Icons.AutoMirrored.Filled.OpenInNew, contentDescription = null)
                            Text(L.t("Open on Computer"), modifier = Modifier.padding(start = 8.dp))
                        }
                    }
                }
            }
            item { Note(L.t("A link opens in the computer's browser. Other text lands on its clipboard. Share text or a link to Nexus from any app to do the same.")) }
        }
        item {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                SectionTitle(L.t("Recent"))
                if (history.isNotEmpty()) TextButton(onClick = onClear) { Text(L.t("Clear all")) }
            }
        }
        if (history.isEmpty()) {
            item { Note(L.t("Nothing sent or received yet.")) }
        } else {
            item {
                Group(history.size) { index ->
                    val record = history[index]
                    val peer = if (record.incoming) L.f("From %@", record.peer) else L.f("To %@", record.peer)
                    HandoffHistoryRow(record, peer, format.format(Date(record.time)), onOpen, onCopy, onDelete)
                }
            }
        }
    }
}

@Composable
private fun HandoffHistoryRow(
    record: HandoffRecord,
    peer: String,
    date: String,
    onOpen: (String) -> Unit,
    onCopy: (String) -> Unit,
    onDelete: (UUID) -> Unit,
) {
    var menuOpen by remember(record.id) { mutableStateOf(false) }
    val link = remember(record.shown) { Handoff.link(record.shown) }
    ItemRow(
        title = record.shown,
        detail = "$peer\n$date",
        icon = if (record.incoming) Icons.AutoMirrored.Filled.CallReceived else Icons.AutoMirrored.Filled.CallMade,
        onLongClick = { menuOpen = true },
        trailing = {
            Box {
                IconButton(onClick = { menuOpen = true }) {
                    Icon(Icons.Filled.MoreVert, contentDescription = L.t("More"))
                }
                DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                    if (link != null) {
                        DropdownMenuItem(
                            text = { Text(L.t("Open")) },
                            leadingIcon = { Icon(Icons.AutoMirrored.Filled.OpenInNew, contentDescription = null) },
                            onClick = {
                                menuOpen = false
                                onOpen(link)
                            },
                        )
                    }
                    DropdownMenuItem(
                        text = { Text(L.t("Copy")) },
                        leadingIcon = { Icon(Icons.Filled.ContentCopy, contentDescription = null) },
                        onClick = {
                            menuOpen = false
                            onCopy(record.shown)
                        },
                    )
                    DropdownMenuItem(
                        text = { Text(L.t("Delete")) },
                        leadingIcon = { Icon(Icons.Filled.Delete, contentDescription = null) },
                        onClick = {
                            menuOpen = false
                            onDelete(record.id)
                        },
                    )
                }
            }
        },
    )
}
