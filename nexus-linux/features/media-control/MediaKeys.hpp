#pragma once

#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace nexus {

// The media keys of a keyboard, sent to the player through MPRIS on the session bus: whatever plays
// on this computer (a browser tab, Spotify, a music player) reacts.

// The MPRIS method for a media-control action: PlayPause, Next, Previous.
std::optional<std::string> mprisMethod(const std::string& action);

// Which player gets the key: the one that plays now, else a paused one, else the first.
// Each entry is the bus name and its PlaybackStatus.
std::optional<std::string> pickPlayer(const std::vector<std::pair<std::string, std::string>>& players);

}
