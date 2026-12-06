#pragma once

namespace nexus {

struct TrackpadDelta {
    double x = 0;
    double y = 0;
};

class TrackpadMotion {
public:
    bool pending() const { return steps_ > 0; }

    void add(double x, double y) {
        remaining_.x += x;
        remaining_.y += y;
        // The first step is sent immediately. Input arriving early shares the
        // remaining steps instead of extending the movement into a new interval.
        if (!pending()) steps_ = 4;
    }

    TrackpadDelta step() {
        if (!pending()) return {};
        const TrackpadDelta delta{remaining_.x / steps_, remaining_.y / steps_};
        remaining_.x -= delta.x;
        remaining_.y -= delta.y;
        --steps_;
        return delta;
    }

    TrackpadDelta finish() {
        const auto delta = remaining_;
        *this = {};
        return delta;
    }

private:
    TrackpadDelta remaining_;
    int steps_ = 0;
};

}
