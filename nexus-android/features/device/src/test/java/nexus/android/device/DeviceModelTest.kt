package nexus.android.device

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DeviceModelTest {
    @Test
    fun storeCodeIsNotTheHeadline() {
        assertTrue(productCode("23030RAC7Y"))
        assertFalse(productCode("Redmi Note 12S"))
        assertEquals("Redmi Note 12S", modelHeadline("23030RAC7Y", "Redmi Note 12S"))
        assertEquals("Pixel 8", modelHeadline("Pixel 8", "Kitchen"))
    }
}
