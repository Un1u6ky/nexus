#pragma once

#include <string>
#include <vector>

namespace nexus {

// The states a live call can have in the NXS1 calls schema.
bool callStateValid(const std::string& state);

// Whether a phone call in this state accepts the action, before the phone's own list of
// available actions is consulted. A phone that does not offer an action must not show it.
bool callStateAllows(const std::string& state, const std::string& action);

// Whether `action` is both valid for the state and listed among the actions the phone offers.
bool callActionAvailable(const std::string& state, const std::vector<std::string>& actions, const std::string& action);

// The value of a call command, checked as the protocol schema checks it:
// keypad is one of "0123456789*#ABCD"; mute is "true" or "false"; other actions take no value.
bool callCommandValid(const std::string& action, const std::string& value, bool hasValue);

}
