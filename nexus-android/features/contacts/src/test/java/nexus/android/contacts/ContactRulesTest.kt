package nexus.android.contacts

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ContactRulesTest {
    @Test
    fun itemKeepsTheLimits() {
        val phones = (0 until 30).map { ContactRules.Labelled("Mobile", "+1 555 $it") } + ContactRules.Labelled("Home", "")
        val item = ContactRules.item("7", "Анна Иванова", null, phones, emptyList())
        assertEquals("Анна Иванова", item.getString("name"))
        assertEquals(16, item.getJSONArray("phones").length())
        assertFalse(item.has("org"))
    }

    @Test
    fun aContactWithoutANameUsesTheCompany() {
        val item = ContactRules.item("8", "", "Nexus Ltd", emptyList(), listOf(ContactRules.Labelled("Work", "a@b.c"), ContactRules.Labelled("Work", "a@b.c")))
        assertEquals("Nexus Ltd", item.getString("name"))
        assertTrue(item.has("org"))
        assertEquals(1, item.getJSONArray("emails").length())
    }
}
