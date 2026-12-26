#include "CallRules.hpp"

#include <algorithm>

namespace nexus {

bool callStateValid(const std::string& state) {
    return state == "idle" || state == "ringing" || state == "dialing" || state == "active" || state == "held" || state == "ended";
}

bool callStateAllows(const std::string& state, const std::string& action) {
    if (action == "answer" || action == "decline") {
        return state == "ringing";
    }
    if (action == "end") {
        return state == "active" || state == "held" || state == "dialing";
    }
    if (action == "hold") {
        return state == "active";
    }
    if (action == "resume") {
        return state == "held";
    }
    if (action == "mute" || action == "keypad") {
        return state == "active" || state == "held";
    }
    return false;
}

bool callActionAvailable(const std::string& state, const std::vector<std::string>& actions, const std::string& action) {
    return callStateAllows(state, action) && std::find(actions.begin(), actions.end(), action) != actions.end();
}

bool callCommandValid(const std::string& action, const std::string& value, bool hasValue) {
    if (action == "keypad") {
        return hasValue && value.size() == 1 && std::string("0123456789*#ABCD").find(value[0]) != std::string::npos;
    }
    if (action == "mute") {
        return hasValue && (value == "true" || value == "false");
    }
    return !hasValue && (action == "answer" || action == "decline" || action == "end" || action == "hold" || action == "resume");
}

}
