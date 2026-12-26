package nexus.android.messages

import android.provider.Telephony.Sms
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SmsStoreTest {
    @Test
    fun storedStatesMatchThePhoneDatabase() {
        assertNull(SmsStore.storedState(Sms.MESSAGE_TYPE_INBOX, Sms.STATUS_COMPLETE))
        assertEquals("failed", SmsStore.storedState(Sms.MESSAGE_TYPE_FAILED, Sms.STATUS_NONE))
        assertEquals("delivered", SmsStore.storedState(Sms.MESSAGE_TYPE_SENT, Sms.STATUS_COMPLETE))
        assertEquals("failed", SmsStore.storedState(Sms.MESSAGE_TYPE_SENT, Sms.STATUS_FAILED))
        assertEquals("sent", SmsStore.storedState(Sms.MESSAGE_TYPE_SENT, Sms.STATUS_PENDING))
        assertEquals("sent", SmsStore.storedState(Sms.MESSAGE_TYPE_SENT, Sms.STATUS_NONE))
    }
}
