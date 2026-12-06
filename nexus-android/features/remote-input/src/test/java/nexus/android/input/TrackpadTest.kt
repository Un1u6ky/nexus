package nexus.android.input

import org.junit.Assert.*
import org.junit.Test

class TrackpadTest {
    @Test fun typingPreservesUnicodeAndSplitsAtWireLimit() {
        val input = "я".repeat(511) + "🙂"
        val events = typing(input)
        assertEquals(listOf(1022, 4), events.map { it.getString("text").toByteArray().size })
        assertEquals(input, events.joinToString("") { it.getString("text") })
        assertTrue(events.all { it.getString("feature") == "remote-input" })
    }

    @Test fun lineBreaksAreKeysAndControlCharactersAreDropped() {
        val events = typing("a\t\r\nb\n")
        assertEquals(listOf("text", "key", "text", "key"), events.map { it.getString("kind") })
        assertEquals("a", events.first().getString("text"))
        assertEquals("enter", events[1].getString("key"))
        assertTrue(typing("\u0000").isEmpty())
    }

    @Test fun tapUsesPeakFingerCountAfterLifts() {
        for ((count, button) in listOf(1 to "left", 2 to "right", 3 to "middle")) {
            val messages = mutableListOf<org.json.JSONObject>()
            val gesture = TrackpadGesture().apply { emit = { messages.add(it) } }
            gesture.begin(0f, 0f, 0)
            for (i in 2..count) gesture.contacts(i, i * 10f, 0f, 10)
            for (i in count - 1 downTo 1) gesture.contacts(i, 0f, 0f, 20)
            gesture.end(30, 30)
            assertEquals(button, messages.single().getString("button"))
        }
    }

    @Test fun dragReleasesOnCancellation() {
        val messages = mutableListOf<org.json.JSONObject>()
        val gesture = TrackpadGesture().apply { emit = { messages.add(it) } }
        gesture.begin(10f, 10f, 0)
        gesture.hold()
        gesture.motion(1, 25f, 10f, 480)
        gesture.cancel()
        assertEquals(listOf("button", "move", "button"), messages.map { it.getString("kind") })
        assertTrue(messages.first().getBoolean("down"))
        assertFalse(messages.last().getBoolean("down"))
    }

    @Test fun scrollRebasesWhenSecondFingerLandsAndStopsMovingAfterItLifts() {
        val messages = mutableListOf<org.json.JSONObject>()
        val gesture = TrackpadGesture().apply { emit = { messages.add(it) } }
        gesture.begin(0f, 0f, 0)
        gesture.contacts(2, 100f, 100f, 20)
        gesture.motion(2, 100f, 110f, 40)
        gesture.contacts(1, 0f, 0f, 50)
        gesture.motion(1, 40f, 0f, 60)
        assertTrue(gesture.end(70, 70))
        assertEquals("scroll", messages.single().getString("kind"))
        assertEquals(-10.0, messages.single().getDouble("dy"), 0.001)
    }

    @Test fun pinchZoomsWithoutScrollingOrClicking() {
        val messages = mutableListOf<org.json.JSONObject>()
        val gesture = TrackpadGesture().apply { emit = { messages.add(it) }; zoomEnabled = true }
        gesture.begin(0f, 0f, 0)
        gesture.contacts(2, 100f, 100f, 20, span = 80f)
        gesture.motion(2, 100f, 100f, 40, span = 100f)
        gesture.motion(2, 100f, 100f, 60, span = 80f)
        gesture.contacts(1, 100f, 100f, 65)
        assertFalse(gesture.end(70, 70))
        assertEquals(listOf("magnify", "magnify", "magnify-end"), messages.map { it.getString("kind") })
        assertEquals(1.25, messages[0].getDouble("scale"), 0.001)
        assertEquals(0.8, messages[1].getDouble("scale"), 0.001)
    }

    @Test fun desktopSwipeRequiresHostSupportAndFiresOnce() {
        for (supported in listOf(false, true)) {
            val messages = mutableListOf<org.json.JSONObject>()
            val gesture = TrackpadGesture().apply { emit = { messages.add(it) }; spaces = supported }
            gesture.begin(0f, 0f, 0)
            gesture.contacts(3, 100f, 0f, 20)
            gesture.motion(3, 50f, 0f, 40)
            gesture.motion(3, 5f, 0f, 60)
            gesture.end(70, 70)
            assertEquals(if (supported) listOf("next") else emptyList<String>(), messages.map { it.getString("direction") })
        }
    }

    @Test fun windowSwitcherStepsWaitsForReleaseAndCancels() {
        val messages = mutableListOf<org.json.JSONObject>()
        val gesture = TrackpadGesture().apply { emit = { messages.add(it) }; windowSwitcher = true }
        gesture.begin(150f, 0f, 0)
        gesture.contacts(3, 150f, 0f, 20)
        gesture.motion(3, 100f, 0f, 40)
        gesture.motion(3, 60f, 0f, 60)
        gesture.holdWindowSwitcher()
        gesture.motion(3, 100f, 0f, 80)
        gesture.contacts(2, 100f, 0f, 85)
        assertTrue(gesture.switchingWindows)
        gesture.end(90, 90)
        assertFalse(gesture.switchingWindows)

        gesture.begin(150f, 0f, 100)
        gesture.contacts(3, 150f, 0f, 110)
        gesture.motion(3, 100f, 0f, 120)
        gesture.cancel()
        assertTrue(messages.all { it.getString("kind") == "window-switch" })
        assertEquals(listOf("next", "next", "hold", "previous", "commit", "next", "cancel"),
            messages.map { it.getString("action") })
    }
}
