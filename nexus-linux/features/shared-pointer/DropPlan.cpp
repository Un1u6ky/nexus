#include "DropPlan.hpp"

namespace nexus {

std::optional<std::string> DropPlan::peer() const {
    if (phase_ == Phase::Held || phase_ == Phase::Dragging) return peer_;
    return std::nullopt;
}

std::optional<DropPlan::Action> DropPlan::held(const std::string& from, std::int64_t nowMs) {
    if (!earlyPaths_.empty() && earlyPeer_ == from && nowMs - earlyAt_ <= kEarlyLimitMs) {
        auto paths = std::move(earlyPaths_);
        earlyPaths_.clear();
        phase_ = Phase::Dragging;
        peer_ = from;
        return Action{Kind::Start, std::move(paths)};
    }
    earlyPaths_.clear();
    phase_ = Phase::Held;
    peer_ = from;
    return std::nullopt;
}

std::optional<DropPlan::Action> DropPlan::ready(const std::string& from, const std::vector<std::string>& paths, std::int64_t nowMs) {
    if (paths.empty()) return std::nullopt;
    if (phase_ == Phase::Held && peer_ == from) {
        phase_ = Phase::Dragging;
        return Action{Kind::Start, paths};
    }
    if (phase_ == Phase::ReleasedEarly && peer_ == from) {
        phase_ = Phase::Idle;
        return Action{Kind::Save, paths};
    }
    if (phase_ == Phase::Idle) {
        earlyPeer_ = from;
        earlyPaths_ = paths;
        earlyAt_ = nowMs;
    }
    return std::nullopt;
}

std::optional<DropPlan::Action> DropPlan::released(const std::string& from) {
    if (phase_ == Phase::Dragging && peer_ == from) {
        phase_ = Phase::Idle;
        return Action{Kind::Drop, {}};
    }
    if (phase_ == Phase::Held && peer_ == from) {
        phase_ = Phase::ReleasedEarly;
    }
    return std::nullopt;
}

std::optional<DropPlan::Action> DropPlan::left(const std::string& from) {
    if (phase_ == Phase::Dragging && peer_ == from) {
        phase_ = Phase::Idle;
        return Action{Kind::Cancel, {}};
    }
    if (phase_ == Phase::Held && peer_ == from) {
        phase_ = Phase::Idle;
    }
    return std::nullopt;
}

}
