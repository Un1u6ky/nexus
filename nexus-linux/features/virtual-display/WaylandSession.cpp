#include "WaylandSession.hpp"

#include <algorithm>

namespace nexus {
namespace {

bool has(const std::vector<std::string>& list, const std::string& name) {
    return !name.empty() && std::find(list.begin(), list.end(), name) != list.end();
}

bool endsWith(const std::string& text, const std::string& tail) {
    return text.size() > tail.size() && text.compare(text.size() - tail.size(), tail.size(), tail) == 0;
}

}

std::string waylandSessionFor(const std::string& current, const std::vector<std::string>& waylandSessions) {
    if (endsWith(current, "-wayland") && has(waylandSessions, current)) {
        return current;
    }
    // ubuntu → ubuntu-wayland: the same desktop, asked for on Wayland.
    if (has(waylandSessions, current + "-wayland")) {
        return current + "-wayland";
    }
    // gnome-xorg → gnome: plain GNOME is Wayland by itself.
    if (endsWith(current, "-xorg") && has(waylandSessions, current.substr(0, current.size() - 5))) {
        return current.substr(0, current.size() - 5);
    }
    for (const char* known : {"ubuntu-wayland", "gnome-wayland", "gnome"}) {
        if (has(waylandSessions, known)) {
            return known;
        }
    }
    return {};
}

}
