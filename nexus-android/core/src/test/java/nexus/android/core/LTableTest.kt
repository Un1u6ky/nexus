package nexus.android.core

import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Test

class LTableTest {
    private val table = LTable(
        mapOf(
            "Settings" to "Настройки",
            "Send to %@" to "Отправить на %@",
            "%lld %% charged" to "%lld %% заряда",
            "Online" to "В сети",
            "LAN" to "Локальная сеть",
            "Sent to %@." to "Отправлено на %@.",
        ),
    )

    @Test
    fun exactKeys() {
        assertEquals("Настройки", table.translate("Settings"))
        assertEquals("Unknown", table.translate("Unknown"))
    }

    @Test
    fun keysWithHolesMatchFilledText() {
        assertEquals("Отправить на Mac", table.translate("Send to Mac"))
        assertEquals("Отправлено на PC.", table.translate("Sent to PC."))
    }

    @Test
    fun partsOfALine() {
        assertEquals("Локальная сеть · В сети", table.translate("LAN · Online"))
    }

    @Test
    fun fillPutsValuesInOrder() {
        assertEquals("Send to Mac", LTable.fill("Send to %@", arrayOf("Mac")))
        assertEquals("1 and 2", LTable.fill("%lld and %@", arrayOf<Any?>(1, "2")))
    }

    @Test
    fun choiceFollowsTheSystem() {
        assertEquals(L.RUSSIAN, L.resolve(L.SYSTEM, Locale("ru")))
        assertEquals(L.ENGLISH, L.resolve(L.SYSTEM, Locale.GERMAN))
        assertEquals(L.ENGLISH, L.resolve(L.ENGLISH, Locale("ru")))
    }

    @Test
    fun lUsesTheTable() {
        L.use(table, L.RUSSIAN)
        assertEquals("Отправить на Mac", L.f("Send to %@", "Mac"))
        assertEquals("Настройки", L.t("Settings"))
        L.use(table, L.ENGLISH)
        assertEquals("Send to Mac", L.f("Send to %@", "Mac"))
    }
}
