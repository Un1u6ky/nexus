#include "PresenceRule.hpp"

namespace nexus {

std::string presenceState(bool locked, std::int64_t idleSeconds) {
    if (locked) {
        return "locked";
    }
    return idleSeconds >= kIdleAfterSeconds ? "idle" : "active";
}

std::string presenceLabel(const std::string& state) {
    if (state == "active") return "Active";
    if (state == "idle") return "Idle";
    if (state == "locked") return "Locked";
    if (state == "background") return "In background";
    return {};
}

void AwayWatch::heard(int rssi, std::int64_t nowSeconds) {
    // Smoothed, so one weak packet does not count as the phone leaving.
    signal_ = signal_ ? *signal_ * 0.7 + rssi * 0.3 : static_cast<double>(rssi);
    lastHeard_ = nowSeconds;
    armed_ = true;
    if (*signal_ < rule_.farRssi) {
        if (!farSince_) {
            farSince_ = nowSeconds;
        }
    } else {
        farSince_.reset();
    }
}

bool AwayWatch::shouldLock(std::int64_t nowSeconds, std::int64_t idleSeconds, bool locked) const {
    if (!armed_ || locked || idleSeconds < rule_.idleAtLeastSeconds) {
        return false;
    }
    const bool gone = lastHeard_ && nowSeconds - *lastHeard_ >= rule_.goneAfterSeconds;
    const bool far = farSince_ && nowSeconds - *farSince_ >= rule_.farForSeconds;
    return gone || far;
}

void AwayWatch::locked() {
    armed_ = false;
    farSince_.reset();
    signal_.reset();
}

void AwayWatch::reset() {
    locked();
    lastHeard_.reset();
}

}
