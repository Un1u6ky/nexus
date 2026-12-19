#include "QuietRules.hpp"

namespace nexus {

bool quietTakes(const QuietState& local, const QuietState& incoming) {
    return incoming.on != local.on && (incoming.since > local.since || (incoming.since == local.since && incoming.on));
}

std::optional<bool> quietFromBanners(const std::string& text) {
    if (text.find("false") != std::string::npos) {
        return true;
    }
    if (text.find("true") != std::string::npos) {
        return false;
    }
    return std::nullopt;
}

}
