#include "LaunchSplash.hpp"

#include <algorithm>
#include <cmath>

namespace nexus {

bool LaunchSplash::take(bool hiddenLaunch, bool quietLaunch) {
    const bool wanted = due(hiddenLaunch, quietLaunch);
    used_ = true;
    return wanted;
}

LaunchSplash::Step LaunchSplash::at(double time) {
    return time < kLogoStart ? Step::Background
        : time < kPulseStart ? Step::Logo
        : time < kTextStart ? Step::Pulse
        : time < kAppStart ? Step::Text
                           : Step::App;
}

double LaunchSplash::progress(double time, double from, double to) {
    if (to <= from) {
        return time >= to ? 1 : 0;
    }
    const double linear = std::clamp((time - from) / (to - from), 0.0, 1.0);
    return 1 - std::pow(1 - linear, 3);
}

}
