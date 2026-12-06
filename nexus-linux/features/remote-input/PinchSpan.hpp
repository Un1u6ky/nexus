#pragma once

#include <algorithm>
#include <cmath>

namespace nexus {

class PinchSpan {
public:
    // These are touchpad coordinates at 40 units/mm.
    static constexpr int center = 2200;
    static constexpr int neutral = 2400;

    // Wait until the contacts can move far enough for libinput to recognize a
    // pinch. A tiny change ending here must not register as a two-finger tap.
    int update(double scale) {
        span_ = std::clamp(span_ * scale, 400.0, 4000.0);
        if (!started_ && std::abs(span_ - neutral) < 200) return 0;
        started_ = true;
        return static_cast<int>(std::lround(span_));
    }

private:
    double span_ = neutral;
    bool started_ = false;
};

}
