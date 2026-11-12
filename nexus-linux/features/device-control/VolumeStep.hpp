#pragma once

#include <optional>
#include <string>

namespace nexus {

// The volume one step up or down, in sixteenths as on the Mac and Windows, so the phone's remote
// moves the same on every computer.
double nextVolume(double level, bool up);

struct VolumeReading {
    double volume = 0;
    bool muted = false;
};

// What `wpctl get-volume` prints: "Volume: 0.45" or "Volume: 0.45 [MUTED]".
std::optional<VolumeReading> parseVolume(const std::string& text);

// What a command a phone sent is called on the Remote control page, in English.
std::string controlActionName(const std::string& action);

}
