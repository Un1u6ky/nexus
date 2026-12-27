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

// The call window state of a headset call, its caller split into a number or a name, and the
// controls available for it. An idle or unknown state gives an empty state and no actions.
struct HeadsetCall {
    std::string state;
    std::string direction;
    std::string number;
    std::string name;
    std::vector<std::string> actions;
};
HeadsetCall headsetCallView(const std::string& callState, const std::string& caller,
                           const std::string& callerNumber = {});

// Call audio is routed to this computer only for an active call.
bool headsetNeedsAudio(const std::string& state);

}
