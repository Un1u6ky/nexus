#include "HeadsetRules.hpp"

#include <algorithm>
#include <cctype>
#include <string>

namespace nexus {
namespace {

int stateRank(const std::string& state) {
    if (state == "active") return 6;
    if (state == "held") return 5;
    if (state == "incoming") return 4;
    if (state == "waiting") return 3;
    if (state == "dialing") return 2;
    if (state == "alerting") return 1;
    return 0;
}

}

std::string headsetCallState(const std::string& telephonyState) {
    if (telephonyState == "active") return "active";
    if (telephonyState == "held") return "held";
    if (telephonyState == "incoming" || telephonyState == "waiting") return "incoming";
    if (telephonyState == "dialing" || telephonyState == "alerting") return "outgoing";
    return "idle";
}

std::size_t headsetCallIndex(const std::vector<std::string>& telephonyStates) {
    std::size_t best = telephonyStates.size();
    int bestRank = 0;
    for (std::size_t i = 0; i < telephonyStates.size(); ++i) {
        const int rank = stateRank(telephonyStates[i]);
        if (rank > bestRank) {
            bestRank = rank;
            best = i;
        }
    }
    return best;
}

namespace {

std::string trimmed(const std::string& text) {
    std::size_t first = 0;
    std::size_t last = text.size();
    while (first < last && std::isspace(static_cast<unsigned char>(text[first]))) ++first;
    while (last > first && std::isspace(static_cast<unsigned char>(text[last - 1]))) --last;
    return text.substr(first, last - first);
}

bool looksLikeNumber(const std::string& text) {
    bool digit = false;
    for (unsigned char c : text) {
        if (c >= '0' && c <= '9') {
            digit = true;
            continue;
        }
        if (c >= 0x80 || std::isalpha(c)) return false;
    }
    return digit;
}

}

HeadsetCall headsetCallView(const std::string& callState, const std::string& caller,
                           const std::string& callerNumber) {
    HeadsetCall view;
    if (callState == "incoming") {
        view.state = "ringing";
        view.direction = "incoming";
        view.actions = {"answer", "decline"};
    } else if (callState == "outgoing") {
        view.state = "dialing";
        view.direction = "outgoing";
        view.actions = {"end"};
    } else if (callState == "active") {
        view.state = "active";
        view.direction = "incoming";
        view.actions = {"end", "keypad"};
    } else if (callState == "held") {
        view.state = "held";
        view.direction = "incoming";
        view.actions = {"end"};
    } else {
        return view;
    }
    const std::string rawCaller = trimmed(caller);
    const std::string rawNumber = trimmed(callerNumber);
    if (!rawCaller.empty()) {
        if (!looksLikeNumber(rawCaller)) {
            view.name = rawCaller;
            view.number = rawNumber;
        } else {
            view.number = rawNumber.empty() ? rawCaller : rawNumber;
        }
    } else {
        view.number = rawNumber;
    }
    return view;
}

bool headsetNeedsAudio(const std::string& state) {
    return state == "active";
}

}
