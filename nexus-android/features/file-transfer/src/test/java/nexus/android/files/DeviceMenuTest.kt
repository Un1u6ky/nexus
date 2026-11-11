package nexus.android.files

import org.junit.Assert.assertEquals
import org.junit.Test

class DeviceMenuTest {
    @Test
    fun touchAndHoldOffersHistoryThenRemoveThenBlock() {
        assertEquals(listOf("History", "Remove", "Block"), DeviceMenu.items)
    }
}
