package nexus.android.display

import android.view.KeyEvent

/** Android physical keyboard keys mapped to the Mac key codes used by NXRD hosts. */
object DisplayKeyboard {
    private val letters = intArrayOf(0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6)
    private val numbers = intArrayOf(29, 18, 19, 20, 21, 23, 22, 26, 28, 25)
    private val functions = intArrayOf(122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111)
    private val keypad = intArrayOf(82, 83, 84, 85, 86, 87, 88, 89, 91, 92)

    fun macCode(key: Int): Int? = when (key) {
        in KeyEvent.KEYCODE_A..KeyEvent.KEYCODE_Z -> letters[key - KeyEvent.KEYCODE_A]
        in KeyEvent.KEYCODE_0..KeyEvent.KEYCODE_9 -> numbers[key - KeyEvent.KEYCODE_0]
        in KeyEvent.KEYCODE_F1..KeyEvent.KEYCODE_F12 -> functions[key - KeyEvent.KEYCODE_F1]
        in KeyEvent.KEYCODE_NUMPAD_0..KeyEvent.KEYCODE_NUMPAD_9 -> keypad[key - KeyEvent.KEYCODE_NUMPAD_0]
        KeyEvent.KEYCODE_ENTER -> 36
        KeyEvent.KEYCODE_ESCAPE -> 53
        KeyEvent.KEYCODE_DEL -> 51
        KeyEvent.KEYCODE_TAB -> 48
        KeyEvent.KEYCODE_SPACE -> 49
        KeyEvent.KEYCODE_MINUS -> 27
        KeyEvent.KEYCODE_EQUALS -> 24
        KeyEvent.KEYCODE_LEFT_BRACKET -> 33
        KeyEvent.KEYCODE_RIGHT_BRACKET -> 30
        KeyEvent.KEYCODE_BACKSLASH -> 42
        KeyEvent.KEYCODE_SEMICOLON -> 41
        KeyEvent.KEYCODE_APOSTROPHE -> 39
        KeyEvent.KEYCODE_GRAVE -> 50
        KeyEvent.KEYCODE_COMMA -> 43
        KeyEvent.KEYCODE_PERIOD -> 47
        KeyEvent.KEYCODE_SLASH -> 44
        KeyEvent.KEYCODE_CAPS_LOCK -> 57
        KeyEvent.KEYCODE_INSERT -> 114
        KeyEvent.KEYCODE_MOVE_HOME -> 115
        KeyEvent.KEYCODE_PAGE_UP -> 116
        KeyEvent.KEYCODE_FORWARD_DEL -> 117
        KeyEvent.KEYCODE_MOVE_END -> 119
        KeyEvent.KEYCODE_PAGE_DOWN -> 121
        KeyEvent.KEYCODE_DPAD_RIGHT -> 124
        KeyEvent.KEYCODE_DPAD_LEFT -> 123
        KeyEvent.KEYCODE_DPAD_DOWN -> 125
        KeyEvent.KEYCODE_DPAD_UP -> 126
        KeyEvent.KEYCODE_NUM_LOCK -> 71
        KeyEvent.KEYCODE_NUMPAD_DIVIDE -> 75
        KeyEvent.KEYCODE_NUMPAD_MULTIPLY -> 67
        KeyEvent.KEYCODE_NUMPAD_SUBTRACT -> 78
        KeyEvent.KEYCODE_NUMPAD_ADD -> 69
        KeyEvent.KEYCODE_NUMPAD_ENTER -> 76
        KeyEvent.KEYCODE_NUMPAD_DOT -> 65
        KeyEvent.KEYCODE_NUMPAD_EQUALS -> 81
        KeyEvent.KEYCODE_CTRL_LEFT -> 59
        KeyEvent.KEYCODE_SHIFT_LEFT -> 56
        KeyEvent.KEYCODE_ALT_LEFT -> 58
        KeyEvent.KEYCODE_META_LEFT -> 55
        KeyEvent.KEYCODE_CTRL_RIGHT -> 62
        KeyEvent.KEYCODE_SHIFT_RIGHT -> 60
        KeyEvent.KEYCODE_ALT_RIGHT -> 61
        KeyEvent.KEYCODE_META_RIGHT -> 54
        else -> null
    }

    fun modifiers(metaState: Int): Int =
        (if (metaState and KeyEvent.META_SHIFT_ON != 0) 1 else 0) or
        (if (metaState and KeyEvent.META_CTRL_ON != 0) 2 else 0) or
        (if (metaState and KeyEvent.META_ALT_ON != 0) 4 else 0) or
        (if (metaState and KeyEvent.META_META_ON != 0) 8 else 0) or
        (if (metaState and KeyEvent.META_CAPS_LOCK_ON != 0) 16 else 0)
}
