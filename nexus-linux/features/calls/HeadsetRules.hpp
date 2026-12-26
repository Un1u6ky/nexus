#pragma once

#include <cstddef>
#include <string>
#include <vector>

namespace nexus {

// The call state Nexus shows for a PipeWire Telephony Call1 state.
// Unknown or disconnected states give "idle".
std::string headsetCallState(const std::string& telephonyState);

// Index of the most important live call in a list of Telephony call states, or npos when none is live.
std::size_t headsetCallIndex(const std::vector<std::string>& telephonyStates);

// Call audio is routed to this computer only for an active call.
bool headsetNeedsAudio(const std::string& state);

}
