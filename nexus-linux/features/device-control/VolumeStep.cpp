#include "VolumeStep.hpp"

#include <algorithm>
#include <charconv>
#include <cmath>

namespace nexus {

double nextVolume(double level, bool up) {
    const double steps = std::round(level * 16.0);
    return std::clamp(steps + (up ? 1.0 : -1.0), 0.0, 16.0) / 16.0;
}

std::optional<VolumeReading> parseVolume(const std::string& text) {
    const std::size_t colon = text.find(':');
    if (colon == std::string::npos) {
        return std::nullopt;
    }
    // Not strtod: Qt puts the process into the system locale, and where the decimal mark is a
    // comma strtod reads "0.45" as 0, so the phone saw silence and every step started from the bottom.
    const char* start = text.data() + colon + 1;
    const char* const last = text.data() + text.size();
    while (start != last && (*start == ' ' || *start == '\t')) {
        ++start;
    }
    double value = 0;
    if (std::from_chars(start, last, value).ec != std::errc()) {
        return std::nullopt;
    }
    VolumeReading reading;
    reading.volume = std::clamp(value, 0.0, 1.0);
    reading.muted = text.find("MUTED") != std::string::npos;
    return reading;
}

std::string controlActionName(const std::string& action) {
    if (action == "lock") return "Lock";
    if (action == "sleep") return "Sleep";
    if (action == "display-sleep") return "Display off";
    if (action == "shutdown") return "Shut down";
    if (action == "volume-up") return "Volume up";
    if (action == "volume-down") return "Volume down";
    if (action == "mute") return "Mute";
    if (action == "set-volume") return "Volume";
    if (action == "play-pause") return "Play or pause";
    if (action == "next") return "Next track";
    if (action == "previous") return "Previous track";
    return action;
}

}
