#include "SmsRules.hpp"

#include <cctype>

namespace nexus {

bool smsAddressAllowed(const std::string& address) {
    if (address.empty() || address.size() > 64) {
        return false;
    }
    bool digit = false;
    for (const char letter : address) {
        const auto code = static_cast<unsigned char>(letter);
        if (code >= '0' && code <= '9') {
            digit = true;
            continue;
        }
        if (std::string(" +-().*#,;").find(letter) == std::string::npos) {
            return false;
        }
    }
    return digit;
}

bool smsBodyAllowed(const std::string& body) {
    if (body.size() > 4096) {
        return false;
    }
    for (const char letter : body) {
        if (!std::isspace(static_cast<unsigned char>(letter))) {
            return true;
        }
    }
    return false;
}

bool smsStateKnown(const std::string& state) {
    return state == "sending" || state == "sent" || state == "delivered" || state == "failed" || state == "timeout";
}

bool smsStateFinal(const std::string& state) {
    return state == "delivered" || state == "failed";
}

bool smsStateTransition(const std::string& current, const std::string& incoming, std::string& next) {
    next.clear();
    if (!smsStateKnown(current) && current != "unknown" && !current.empty()) {
        return false;
    }
    if (incoming != "sent" && incoming != "delivered" && incoming != "failed" && incoming != "timeout") {
        return false;
    }
    if (smsStateFinal(current) || current == incoming) {
        return false;
    }
    if (incoming == "timeout") {
        if (current != "sending" && current != "unknown" && !current.empty()) {
            return false;
        }
    }
    next = incoming;
    return true;
}

}
