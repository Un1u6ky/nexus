#pragma once

#include <cstdint>
#include <string_view>

namespace nexus {

// BlueZ owns an advertisement until Release or a daemon restart. A disconnect
// and the retry timer can both fire while registration is still in flight.
class Advertisement {
public:
    bool begin() {
        if (state_ != Idle) return false;
        state_ = Registering;
        return true;
    }
    std::uint64_t generation() const { return generation_; }
    bool finish(std::uint64_t generation, bool success) {
        if (generation != generation_ || state_ != Registering) return false;
        state_ = success ? Active : Idle;
        return true;
    }
    void reset() {
        ++generation_;
        state_ = Idle;
    }
    bool idle() const { return state_ == Idle; }
    bool registering() const { return state_ == Registering; }

private:
    enum { Idle, Registering, Active } state_ = Idle;
    std::uint64_t generation_ = 0;
};

inline bool needsPhoneLink(std::string_view platform) {
    return platform == "ios" || platform == "android";
}

inline bool usesShortPresence(std::string_view platform) {
    return platform == "windows" || platform == "android";
}

inline bool acceptsPresenceWrite(std::string_view platform) {
    return platform == "macos" || platform == "ios" || usesShortPresence(platform);
}

inline bool needsPresenceAdvertisement(std::string_view platform, bool exchanged) {
    return platform == "android" || (platform == "windows" && !exchanged);
}

// A restarted Windows peripheral may advertise at a new address. Cover the gaps
// between four-second scans briefly, then return to the ordinary scan schedule.
inline bool searchForWindows(std::string_view platform, std::int64_t ageMs) {
    return platform == "windows" && ageMs >= 20000 && ageMs < 90000;
}

// macOS can keep an incoming link open for about 30 s after the last
// transaction. Leave it idle, but refresh before the 45 s sighting expires.
inline constexpr int macLinkQuietMs = 35000;

}
