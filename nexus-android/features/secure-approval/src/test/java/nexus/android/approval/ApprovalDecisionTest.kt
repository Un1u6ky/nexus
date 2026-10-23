package nexus.android.approval

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ApprovalDecisionTest {
    @Test
    fun cancelLeavesTheRequest() {
        assertTrue("the person can cancel", ApprovalDecision.cancelled(ApprovalDecision.userCancel))
        assertTrue("the app can cancel", ApprovalDecision.cancelled(ApprovalDecision.appCancel))
        assertTrue("the system can cancel", ApprovalDecision.cancelled(ApprovalDecision.systemCancel))
        assertFalse("a failed check is not a cancel", ApprovalDecision.cancelled(ApprovalDecision.failed))
        assertFalse("a missing error is not a cancel", ApprovalDecision.cancelled(null))
    }

    @Test
    fun outcomeMatchesTheOtherApps() {
        val allowed = ApprovalDecision.outcome(confirmed = true, cancelled = false)
        assertTrue("a confirmed pairing is allowed", allowed.ok)
        assertNull(allowed.message)
        val cancelled = ApprovalDecision.outcome(confirmed = false, cancelled = true)
        assertFalse(cancelled.ok)
        assertNull("a cancelled pairing leaves no error", cancelled.message)
        val rejected = ApprovalDecision.outcome(confirmed = false, cancelled = false)
        assertFalse(rejected.ok)
        assertEquals("any other failure is reported", ApprovalDecision.rejectedMessage, rejected.message)
        assertEquals(
            "a phone without a passcode explains why pairing stopped",
            "Set a device passcode before pairing a new device.",
            ApprovalDecision.passcodeMessage,
        )
    }
}
