package nexus.android.calls

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PhoneDialTest {
    @Test
    fun keepsWhatTheDialerTakes() {
        assertEquals("+15551234567", PhoneDial.digits("+1 (555) 123-4567"))
        assertEquals("*21#", PhoneDial.digits("tel:*21#"))
        assertNull(PhoneDial.digits("call me"))
    }
}
