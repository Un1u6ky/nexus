package nexus.android.notifications

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Message
import androidx.compose.material.icons.filled.Call
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.outlined.Inbox
import androidx.compose.material.icons.outlined.TextSnippet
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import java.text.DateFormat
import java.util.Date
import java.util.UUID
import nexus.android.core.L
import nexus.android.core.MessageCompose
import nexus.android.ui.Empty
import nexus.android.ui.Group
import nexus.android.ui.ItemRow
import nexus.android.ui.Note
import nexus.android.ui.Page

/** What a computer handed to this phone. */
sealed class InboxKind {
    data class Link(val url: String) : InboxKind()
    data class Text(val text: String) : InboxKind()
    data class Call(val number: String, val name: String?) : InboxKind()
    data class Message(val compose: MessageCompose) : InboxKind()
}

data class InboxItem(
    val peer: String,
    val kind: InboxKind,
    val done: Boolean = false,
    val time: Long = System.currentTimeMillis(),
    val id: UUID = UUID.randomUUID(),
)

/** The list rules, apart from the screen: newest first, at most 100, done marks. */
object InboxRules {
    const val LIMIT = 100

    fun add(items: List<InboxItem>, item: InboxItem): List<InboxItem> = (listOf(item) + items).take(LIMIT)

    fun done(items: List<InboxItem>, id: UUID): List<InboxItem> = items.map { if (it.id == id) it.copy(done = true) else it }

    fun waiting(items: List<InboxItem>): Int = items.count { !it.done }

    fun title(kind: InboxKind): String = when (kind) {
        is InboxKind.Link -> kind.url
        is InboxKind.Text -> kind.text.lineSequence().take(3).joinToString("\n")
        is InboxKind.Call -> listOfNotNull(kind.name?.takeIf { it.isNotBlank() }, kind.number).joinToString(" · ")
        is InboxKind.Message -> kind.compose.recipients.joinToString(", ").ifBlank { kind.compose.body.take(80) }
    }
}

/** The Inbox tab: links, text, numbers to call, and messages to write that computers sent. */
@Composable
fun InboxScreen(items: List<InboxItem>, onAct: (InboxItem) -> Unit, onClear: () -> Unit) {
    val format = remember { DateFormat.getTimeInstance(DateFormat.SHORT) }
    Page {
        if (items.isEmpty()) {
            item {
                Empty(
                    Icons.Outlined.Inbox,
                    L.t("Nothing here yet."),
                    L.t("A computer can send a link, a number to call, or a message to write. While Nexus is on screen it opens at once; otherwise it waits here."),
                )
            }
            return@Page
        }
        item {
            Group(items.size) { index ->
                val entry = items[index]
                val time = format.format(Date(entry.time))
                val (icon, kind, action) = when (entry.kind) {
                    is InboxKind.Link -> Triple(Icons.Filled.Link, L.t("Link"), L.t("Open"))
                    is InboxKind.Text -> Triple(Icons.Outlined.TextSnippet, L.t("Text"), L.t("Copy"))
                    is InboxKind.Call -> Triple(Icons.Filled.Call, L.t("Call"), L.t("Call"))
                    is InboxKind.Message -> Triple(Icons.AutoMirrored.Filled.Message, L.t("Message"), L.t("Write"))
                }
                ItemRow(
                    title = InboxRules.title(entry.kind),
                    detail = L.f("%@ from %@ · %@", kind, entry.peer, time),
                    icon = icon,
                    active = !entry.done,
                    onClick = { onAct(entry) },
                    trailing = {
                        if (entry.done) {
                            TextButton(onClick = { onAct(entry) }) { Text(action) }
                        } else {
                            FilledTonalButton(onClick = { onAct(entry) }) { Text(action) }
                        }
                    },
                )
            }
        }
        item { TextButton(onClick = onClear) { Text(L.t("Clear")) } }
        item { Note(L.t("A number opens in the dialer and a message in Messages: you place the call and send the message yourself.")) }
    }
}
