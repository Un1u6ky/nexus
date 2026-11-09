package nexus.android.contacts

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.provider.ContactsContract
import java.util.UUID
import java.util.concurrent.Executors
import nexus.android.core.FeatureName
import nexus.android.core.FeaturePaging
import nexus.android.core.FeatureWire
import nexus.android.core.L
import nexus.android.core.ListRequest
import org.json.JSONArray
import org.json.JSONObject

/** One contact as the other apps send it, cut to the limits the core checks. */
object ContactRules {
    data class Labelled(val label: String, val value: String)

    fun item(id: String, name: String, org: String?, phones: List<Labelled>, emails: List<Labelled>): JSONObject {
        val shown = name.ifBlank { org?.takeIf { it.isNotBlank() } ?: L.t("No name") }
        return JSONObject()
            .put("id", FeatureWire.id(id))
            .put("name", FeatureWire.cut(shown, 256))
            .apply { if (!org.isNullOrBlank()) put("org", FeatureWire.cut(org, 256)) }
            .put("phones", labelled(phones))
            .put("emails", labelled(emails))
    }

    private fun labelled(values: List<Labelled>): JSONArray = JSONArray().apply {
        values.filter { it.value.isNotBlank() }.distinctBy { it.value }.take(16).forEach {
            put(JSONObject().put("label", FeatureWire.cut(it.label, 64)).put("value", FeatureWire.cut(it.value, 256)))
        }
    }
}

/**
 * Answers a trusted computer that reads this phone's contacts, when Contacts is turned on under
 * Settings › Share from this phone and Android allowed reading them.
 */
class ContactSharing(private val context: Context) {
    var reply: ((String, UUID) -> Unit)? = null
    private val work = Executors.newSingleThreadExecutor()

    companion object {
        const val PERMISSION = Manifest.permission.READ_CONTACTS

        fun allowed(context: Context): Boolean = context.checkSelfPermission(PERMISSION) == PackageManager.PERMISSION_GRANTED
    }

    fun handle(json: String, from: UUID, enabled: Boolean) {
        val request = ListRequest.decode(json) ?: return
        if (!enabled) return fail("disabled", request.requestId, from)
        if (!allowed(context)) return fail("denied", request.requestId, from)
        work.execute { runCatching { send(request, from) } }
    }

    private fun fail(reason: String, requestId: String, peer: UUID) {
        reply?.invoke(FeatureWire.error(FeatureName.CONTACTS, requestId, reason), peer)
    }

    private class Draft(val id: String, var name: String, var org: String? = null) {
        val phones = mutableListOf<ContactRules.Labelled>()
        val emails = mutableListOf<ContactRules.Labelled>()
    }

    private fun send(request: ListRequest, peer: UUID) {
        val resolver = context.contentResolver
        val contacts = LinkedHashMap<String, Draft>()
        resolver.query(
            ContactsContract.Contacts.CONTENT_URI,
            arrayOf(ContactsContract.Contacts._ID, ContactsContract.Contacts.DISPLAY_NAME_PRIMARY),
            null,
            null,
            "${ContactsContract.Contacts.DISPLAY_NAME_PRIMARY} COLLATE LOCALIZED ASC",
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                val id = cursor.getString(0) ?: continue
                contacts[id] = Draft(id, cursor.getString(1).orEmpty())
            }
        }
        val total = contacts.size
        val start = request.offset.coerceAtMost(total)
        val slice = contacts.values.drop(start).take(request.limit)
        val wanted = slice.associateBy { it.id }
        if (wanted.isNotEmpty()) {
            val types = arrayOf(ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE, ContactsContract.CommonDataKinds.Email.CONTENT_ITEM_TYPE, ContactsContract.CommonDataKinds.Organization.CONTENT_ITEM_TYPE)
            val ids = wanted.keys.joinToString(",") { "?" }
            resolver.query(
                ContactsContract.Data.CONTENT_URI,
                arrayOf(ContactsContract.Data.CONTACT_ID, ContactsContract.Data.MIMETYPE, ContactsContract.Data.DATA1, ContactsContract.Data.DATA2, ContactsContract.Data.DATA3),
                "${ContactsContract.Data.CONTACT_ID} IN ($ids) AND ${ContactsContract.Data.MIMETYPE} IN (?,?,?)",
                wanted.keys.toTypedArray() + types,
                null,
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    val draft = wanted[cursor.getString(0)] ?: continue
                    val value = cursor.getString(2).orEmpty()
                    val type = cursor.getInt(3)
                    val custom = cursor.getString(4)
                    when (cursor.getString(1)) {
                        ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE ->
                            draft.phones += ContactRules.Labelled(ContactsContract.CommonDataKinds.Phone.getTypeLabel(context.resources, type, custom).toString(), value)
                        ContactsContract.CommonDataKinds.Email.CONTENT_ITEM_TYPE ->
                            draft.emails += ContactRules.Labelled(ContactsContract.CommonDataKinds.Email.getTypeLabel(context.resources, type, custom).toString(), value)
                        ContactsContract.CommonDataKinds.Organization.CONTENT_ITEM_TYPE -> if (draft.org == null && value.isNotBlank()) draft.org = value
                    }
                }
            }
        }
        val items = slice.map { ContactRules.item(it.id, it.name, it.org, it.phones, it.emails) }
        var offset = start
        for (page in FeaturePaging.pages(items)) {
            val body = FeatureWire.body(FeatureName.CONTACTS, "items")
                .put("requestId", request.requestId)
                .put("total", total)
                .put("offset", offset)
                .put("items", FeaturePaging.array(page))
            offset += page.size
            reply?.invoke(body.toString(), peer)
        }
    }
}
