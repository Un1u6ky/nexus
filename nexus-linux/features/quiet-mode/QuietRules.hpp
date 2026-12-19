#pragma once

#include <cstdint>
#include <optional>
#include <string>

namespace nexus {

// Do not disturb on one device, and when it last changed there (unix seconds).
struct QuietState {
    bool on = false;
    std::uint64_t since = 0;
};

// Whether a state another device sent is taken here: it differs, and it is not older than this
// device's own last change. The active mode wins when independent changes have the same timestamp.
bool quietTakes(const QuietState& local, const QuietState& incoming);

// GNOME keeps Do not disturb as "show notification banners": false means quiet. The text is what
// `gsettings get` or `gsettings monitor` prints.
std::optional<bool> quietFromBanners(const std::string& text);

}
