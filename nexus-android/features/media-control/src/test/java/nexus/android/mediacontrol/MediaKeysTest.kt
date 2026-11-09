package nexus.android.mediacontrol

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class MediaKeysTest {
    @Test
    fun keysBecomeComputerActions() {
        assertEquals("play-pause", MediaKeys.action(KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE))
        assertEquals("play-pause", MediaKeys.action(KeyEvent.KEYCODE_HEADSETHOOK))
        assertEquals("next", MediaKeys.action(KeyEvent.KEYCODE_MEDIA_NEXT))
        assertEquals("previous", MediaKeys.action(KeyEvent.KEYCODE_MEDIA_PREVIOUS))
        assertNull(MediaKeys.action(KeyEvent.KEYCODE_A))
    }
}
