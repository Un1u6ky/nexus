#include "CaptureFormat.hpp"

#include <algorithm>

namespace nexus {
namespace {

constexpr std::uint32_t fourcc(char a, char b, char c, char d) {
    return static_cast<std::uint32_t>(a) | static_cast<std::uint32_t>(b) << 8 | static_cast<std::uint32_t>(c) << 16 | static_cast<std::uint32_t>(d) << 24;
}

}

void bt709Limited(double r, double g, double b, double& y, double& cb, double& cr) {
    y = 16.0 + (0.2126 * r + 0.7152 * g + 0.0722 * b) * 219.0;
    cb = 128.0 + (-0.1146 * r - 0.3854 * g + 0.5 * b) * 224.0;
    cr = 128.0 + (0.5 * r - 0.4542 * g - 0.0458 * b) * 224.0;
}

std::uint32_t drmFourcc(std::uint32_t spaFormat) {
    // SPA names bytes in memory order, DRM names a little-endian word: SPA BGRx is DRM XRGB8888.
    switch (spaFormat) {
    case 7: return fourcc('X', 'B', '2', '4');  // RGBx
    case 8: return fourcc('X', 'R', '2', '4');  // BGRx
    case 11: return fourcc('A', 'B', '2', '4'); // RGBA
    case 12: return fourcc('A', 'R', '2', '4'); // BGRA
    default: return 0;
    }
}

StreamRate streamRate(int fps, bool virtualMonitor) {
    const int rate = std::max(1, fps);
    if (virtualMonitor) {
        return {rate * 2, rate * 2, rate * 2};
    }
    return {rate * 2, 0, rate * 2};
}

}
