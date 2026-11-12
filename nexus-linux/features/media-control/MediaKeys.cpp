#include "MediaKeys.hpp"

namespace nexus {

std::optional<std::string> mprisMethod(const std::string& action) {
    if (action == "play-pause") return "PlayPause";
    if (action == "next") return "Next";
    if (action == "previous") return "Previous";
    return std::nullopt;
}

std::optional<std::string> pickPlayer(const std::vector<std::pair<std::string, std::string>>& players) {
    if (players.empty()) {
        return std::nullopt;
    }
    for (const char* wanted : {"Playing", "Paused"}) {
        for (const auto& [name, status] : players) {
            if (status == wanted) {
                return name;
            }
        }
    }
    return players.front().first;
}

}
