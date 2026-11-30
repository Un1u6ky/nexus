#pragma once

#include <cstdint>
#include <optional>
#include <string>

namespace nexus {

// Five minutes without a key or a pointer move count as idle.
inline constexpr std::int64_t kIdleAfterSeconds = 300;

// What this computer tells trusted devices about itself: "locked", "idle", or "active".
std::string presenceState(bool locked, std::int64_t idleSeconds);
// The word shown next to a confirmed device for a state it sent: Active, Idle, Locked, or
// In background (a phone). Empty for a state this app does not know.
std::string presenceLabel(const std::string& state);
// A device heard from gets this computer's state back when it was not told in the last half minute,
// as on the Mac and Windows. Two computers that both answer stop after one round.
inline constexpr std::int64_t kAnswerAfterSeconds = 30;
bool presenceAnswers(std::optional<std::int64_t> lastSentSeconds, std::int64_t nowSeconds);

// When to lock this PC because the chosen phone went away, as on the Mac and Windows: the phone's
// Bluetooth signal is gone or weak for a while, and nobody has used the PC for half a minute.
struct AwayRule {
    // A signal weaker than this counts as far. Close by is about -50 to -70 dBm.
    double farRssi = -85;
    // Lock when the signal stayed far this long.
    std::int64_t farForSeconds = 25;
    // Lock when the phone was not heard at all for this long.
    std::int64_t goneAfterSeconds = 45;
    // Never lock while someone is using the PC.
    std::int64_t idleAtLeastSeconds = 30;
    // A signal older than this is no longer shown, and the next one starts the average anew.
    std::int64_t signalFreshSeconds = 10;
};

// Follows one phone's signal and says when the PC should lock. It locks once, then waits until the
// phone is heard again, so a phone that stays away does not lock the PC right after it is unlocked.
class AwayWatch {
public:
    explicit AwayWatch(AwayRule rule = {}) : rule_(rule) {}

    // The phone's advertisement was heard this strong, in dBm.
    void heard(int rssi, std::int64_t nowSeconds);
    // The phone is connected some other way (an iPhone over ANCS): it is near, but its signal is not known.
    void connected(std::int64_t nowSeconds);
    bool shouldLock(std::int64_t nowSeconds, std::int64_t idleSeconds, bool locked) const;
    void locked();
    void reset();

    // The averaged signal, only while it was heard within signalFreshSeconds.
    std::optional<double> signal(std::int64_t nowSeconds) const;
    std::optional<std::int64_t> lastHeard() const { return lastHeard_; }

private:
    AwayRule rule_;
    std::optional<double> signal_;
    std::optional<std::int64_t> signalAt_;
    std::optional<std::int64_t> lastHeard_;
    std::optional<std::int64_t> farSince_;
    bool armed_ = false;
};

}
