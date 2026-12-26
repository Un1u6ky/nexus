package nexus.android.calls

import android.Manifest
import android.telecom.Call
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CallStateTest {
    @Test
    fun numbersFitTheSchema() {
        assertEquals("+31 (20) 555-0100", CallWire.cleanNumber(" +31 (20) 555-0100 "))
        assertEquals("112", CallWire.cleanNumber("112"))
        assertEquals("", CallWire.cleanNumber("call me"))
        assertEquals("", CallWire.cleanNumber("1234567890".repeat(7)))
        assertEquals("", CallWire.cleanNumber("+"))
        assertEquals("", CallWire.cleanNumber(null))
    }

    @Test
    fun wireKeepsOnlySupportedActionsAndSanitizesFields() {
        val info = CallInfo(
            callId = "call-1",
            state = "active",
            direction = "outgoing",
            number = "+1 555",
            name = "Anna",
            app = "Phone",
            since = 1234,
            actions = listOf("answer", "end", "bogus", "end", "mute"),
        )
        val json = JSONObject(CallWire.encode(info, "state"))
        assertEquals("calls", json.getString("feature"))
        assertEquals("state", json.getString("kind"))
        assertEquals("call-1", json.getString("callId"))
        assertEquals("active", json.getString("state"))
        assertEquals("outgoing", json.getString("direction"))
        assertEquals("+1 555", json.getString("number"))
        assertEquals("Anna", json.getString("name"))
        assertEquals("Phone", json.getString("app"))
        assertEquals(1234, json.getLong("since"))
        val actions = json.getJSONArray("actions")
        assertEquals(listOf("answer", "end", "mute"), (0 until actions.length()).map { actions.getString(it) })

        val ended = JSONObject(CallWire.encode(info, "ended"))
        assertEquals("ended", ended.getString("state"))
        assertEquals(0, ended.getJSONArray("actions").length())
        val ringing = JSONObject(CallWire.encode(info.copy(state = "ringing"), "ringing"))
        assertEquals("ringing", ringing.getString("state"))
        val idle = CallWire.idle(99)
        assertEquals("idle", idle.state)
        assertEquals(emptyList<String>(), idle.actions)
        assertNull(JSONObject(CallWire.encode(idle, "state")).opt("name"))
    }

    @Test
    fun callActionsFollowTheStateAndCapabilities() {
        assertEquals(listOf("answer", "decline"), CallRules.actions("ringing"))
        assertEquals(emptyList<String>(), CallRules.actions("ringing", canAnswer = false, canDecline = false))
        assertEquals(listOf("end"), CallRules.actions("dialing"))
        assertEquals(listOf("end", "hold", "mute", "keypad"), CallRules.actions("active", canHold = true, canMute = true))
        assertEquals(listOf("end"), CallRules.actions("active", canHold = false, canMute = false, canKeypad = false))
        assertEquals(listOf("end", "resume", "mute", "keypad"), CallRules.actions("held", canHold = true, canMute = true))
        assertEquals(emptyList<String>(), CallRules.actions("ended"))
    }

    @Test
    fun telecomStatesMapToWireStates() {
        assertEquals("ringing", CallRules.telecomState(Call.STATE_RINGING))
        assertEquals("dialing", CallRules.telecomState(Call.STATE_DIALING))
        assertEquals("dialing", CallRules.telecomState(Call.STATE_CONNECTING))
        assertEquals("active", CallRules.telecomState(Call.STATE_ACTIVE))
        assertEquals("held", CallRules.telecomState(Call.STATE_HOLDING))
        assertEquals("ended", CallRules.telecomState(Call.STATE_DISCONNECTED))
        assertEquals("incoming", CallRules.telecomDirection(Call.Details.DIRECTION_INCOMING))
        assertEquals("outgoing", CallRules.telecomDirection(Call.Details.DIRECTION_OUTGOING))
    }

    @Test
    fun eventsCoverRingingUpdatesAndEnding() {
        fun call(id: String, state: String, since: Long = 1) =
            CallInfo(id, state, "incoming", "123", null, null, since, CallRules.actions(state))

        val ringing = call("c", "ringing")
        assertEquals(listOf(CallEvent("ringing", ringing)), CallEvents.between(null, ringing))
        val active = ringing.copy(state = "active", actions = CallRules.actions("active"))
        assertEquals(listOf(CallEvent("state", active)), CallEvents.between(ringing, active))
        assertEquals(emptyList<CallEvent>(), CallEvents.between(active, active))
        val ended = CallEvents.between(active, null).single()
        assertEquals("ended", ended.kind)
        assertEquals("ended", ended.call.state)
        assertEquals("c", ended.call.callId)
        assertTrue(ended.call.actions.isEmpty())

        val other = call("d", "ringing")
        val switched = CallEvents.between(active, other)
        assertEquals(listOf("ended", "ringing"), switched.map { it.kind })
        assertEquals("c", switched[0].call.callId)
        assertEquals("d", switched[1].call.callId)
    }

    @Test
    fun boardPrefersTheCallThatNeedsAttention() {
        val board = CallBoard()
        val systemActive = CallInfo("sys-1", "active", "outgoing", "123", null, null, 10, listOf("end"))
        val appRinging = CallInfo("app-n1", "ringing", "incoming", "", "Anna", "Chat", 20,
            listOf("answer", "decline"), CallSource.App)
        board.setSystemCalls(listOf(systemActive))
        assertEquals(systemActive, board.current())
        board.setAppCall(appRinging)
        assertEquals(appRinging, board.current())
        board.removeAppCall("app-n1")
        assertEquals(systemActive, board.current())
        board.setSystemCalls(emptyList())
        assertNull(board.current())
    }

    @Test
    fun callSharingPermissionsMatchTheSwitches() {
        assertEquals(setOf(Manifest.permission.READ_PHONE_STATE, Manifest.permission.ANSWER_PHONE_CALLS),
            CallSharing.permissions("calls").toSet())
        assertEquals(setOf(Manifest.permission.READ_CALL_LOG), CallSharing.permissions(CallSharing.HISTORY).toSet())
        assertEquals("call-history", CallSharing.HISTORY)
    }

    @Test
    fun callHistoryNumbersAreClean() {
        assertEquals("+1 (555) 123", phoneNumber(" +1 (555) 123 "))
        assertEquals("", phoneNumber("blocked"))
        assertEquals("", phoneNumber(null))
    }
}
