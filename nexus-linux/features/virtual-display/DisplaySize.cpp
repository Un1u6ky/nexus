#include "DisplaySize.hpp"

#include <algorithm>

namespace nexus {

bool virtualDisplaySize(int screenWidth, int screenHeight, DisplaySize& out) {
    if (screenWidth < 640 || screenHeight < 480) {
        return false;
    }
    const double scale = std::min({1.0, 3840.0 / screenWidth, 2160.0 / screenHeight});
    out.width = static_cast<int>(screenWidth * scale) & ~1;
    out.height = static_cast<int>(screenHeight * scale) & ~1;
    return true;
}

int virtualDisplayRate(int saved) {
    return saved >= 120 ? 120 : 60;
}

}
