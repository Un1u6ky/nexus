package nexus.android.notifications

import org.junit.Assert.*
import org.junit.Test

class OneTimeCodeTest {
    @Test fun recognizesCodesWithEnglishAndRussianHints() {
        assertEquals("482913", OneTimeCode.find("Your verification code is 482913. Do not share it."))
        assertEquals("123456", OneTimeCode.find("Код подтверждения 123 456"))
        assertNull(OneTimeCode.find("Заказ от 19.12.2026, сумма 1234 руб."))
        assertNull(OneTimeCode.find("Call +1 555 1234567"))
    }
}
