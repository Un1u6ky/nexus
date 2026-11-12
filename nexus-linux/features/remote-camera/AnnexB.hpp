#pragma once

#include <cstdint>
#include <vector>

namespace nexus {

// NAL units of an Annex-B access unit, with 3- or 4-byte start codes, as on Windows.
std::vector<std::vector<std::uint8_t>> annexBUnits(const std::uint8_t* data, std::size_t size);
inline std::uint8_t h264Kind(const std::vector<std::uint8_t>& unit) {
    return unit.empty() ? 0 : static_cast<std::uint8_t>(unit[0] & 0x1f);
}

// When a decoded camera frame goes on screen, from its capture time. Port of the Windows FramePacer.
class FramePacer {
public:
    static constexpr double kStartDelayMs = 40;
    static constexpr double kMaxDelayMs = 200;
    // Frames looked at before a surplus of delay is taken back: about a quarter second at 60 fps.
    static constexpr int kWindow = 15;

    double due(double nowMs, double captureMs);
    void reset() { anchored_ = false; }

private:
    double offset_ = 0;
    double lastCapture_ = 0;
    bool anchored_ = false;
    // The least time any frame of this window had before its turn, and how many were looked at.
    double earliest_ = kMaxDelayMs;
    int counted_ = 0;
};

// Fits a w×h picture inside the box, centred, with even sizes: x, y, width, height.
struct Fit {
    int x = 0;
    int y = 0;
    int width = 0;
    int height = 0;
};
Fit letterbox(int width, int height, int boxWidth, int boxHeight);

}
