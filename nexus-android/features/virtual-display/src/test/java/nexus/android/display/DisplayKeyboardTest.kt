package nexus.android.display

import android.view.KeyEvent
import org.junit.Assert.*
import org.junit.Test

class DisplayKeyboardTest {
    @Test fun mapsPhysicalKeysAndModifiersToNxrd() {
        assertEquals(0, DisplayKeyboard.macCode(KeyEvent.KEYCODE_A))
        assertEquals(53, DisplayKeyboard.macCode(KeyEvent.KEYCODE_ESCAPE))
        assertEquals(124, DisplayKeyboard.macCode(KeyEvent.KEYCODE_DPAD_RIGHT))
        assertEquals(55, DisplayKeyboard.macCode(KeyEvent.KEYCODE_META_LEFT))
        assertNull(DisplayKeyboard.macCode(KeyEvent.KEYCODE_HOME))
        assertEquals(9, DisplayKeyboard.modifiers(KeyEvent.META_SHIFT_ON or KeyEvent.META_META_ON))
    }
}
