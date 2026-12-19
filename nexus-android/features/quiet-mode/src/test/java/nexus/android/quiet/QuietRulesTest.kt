package nexus.android.quiet

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class QuietRulesTest {
    @Test
    fun theLastChangeWins() {
        assertTrue(QuietRules.takes(QuietState(false, 10), QuietState(true, 20)))
        assertTrue(QuietRules.takes(QuietState(false, 10), QuietState(true, 10)))
        assertFalse(QuietRules.takes(QuietState(true, 10), QuietState(false, 10)))
        assertFalse(QuietRules.takes(QuietState(false, 30), QuietState(true, 20)))
        assertFalse(QuietRules.takes(QuietState(true, 10), QuietState(true, 99)))
    }

    @Test
    fun aStateGoesOverTheWireAndBack() {
        val state = QuietState(true, 5)
        assertEquals(state, QuietState.decode(state.encode()))
        assertNull(QuietState.decode("""{"feature":"quiet-mode","kind":"state-request"}"""))
        assertNull(QuietState.decode("not json"))
    }

    @Test
    fun anyFilterButAllIsQuiet() {
        assertFalse(QuietRules.quiet(1))
        assertTrue(QuietRules.quiet(2))
        assertTrue(QuietRules.quiet(3))
        assertTrue(QuietRules.quiet(4))
        assertFalse(QuietRules.quiet(0))
    }
}
