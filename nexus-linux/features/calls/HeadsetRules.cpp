#include "HeadsetRules.hpp"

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

bool headsetNeedsAudio(const std::string& state) {
    return state == "active";
}

}
