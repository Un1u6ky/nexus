#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace nexus {

// What this computer does with files dragged in from another one. The pointer packets and
// the files travel on different channels, so either may come first. Port of PointerDropPlan.
class DropPlan {
public:
    enum class Kind { Start, Drop, Cancel, Save };
    struct Action {
        Kind kind;
        std::vector<std::string> paths;
    };
    static constexpr std::int64_t kEarlyLimitMs = 5000;

    std::optional<Action> held(const std::string& from, std::int64_t nowMs);
    std::optional<Action> ready(const std::string& from, const std::vector<std::string>& paths, std::int64_t nowMs);
    std::optional<Action> released(const std::string& from);
    std::optional<Action> left(const std::string& from);
    bool dragging() const { return phase_ == Phase::Dragging; }
    std::optional<std::string> peer() const;

private:
    enum class Phase { Idle, Held, Dragging, ReleasedEarly };
    Phase phase_ = Phase::Idle;
    std::string peer_;
    std::string earlyPeer_;
    std::vector<std::string> earlyPaths_;
    std::int64_t earlyAt_ = 0;
};

}
