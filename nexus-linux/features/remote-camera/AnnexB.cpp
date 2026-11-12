#include "AnnexB.hpp"

#include <algorithm>

namespace nexus {

std::vector<std::vector<std::uint8_t>> annexBUnits(const std::uint8_t* data, std::size_t size) {
    struct Mark {
        std::size_t code;
        std::size_t payload;
    };
    std::vector<Mark> marks;
    std::size_t index = 0;
    while (index + 2 < size) {
        if (index + 3 < size && data[index] == 0 && data[index + 1] == 0 && data[index + 2] == 0 && data[index + 3] == 1) {
            marks.push_back({index, index + 4});
            index += 4;
        } else if (data[index] == 0 && data[index + 1] == 0 && data[index + 2] == 1) {
            marks.push_back({index, index + 3});
            index += 3;
        } else {
            index += 1;
        }
    }
    std::vector<std::vector<std::uint8_t>> units;
    for (std::size_t offset = 0; offset < marks.size(); ++offset) {
        const std::size_t end = offset + 1 < marks.size() ? marks[offset + 1].code : size;
        if (end > marks[offset].payload) {
            units.emplace_back(data + marks[offset].payload, data + end);
        }
    }
    return units;
}

double FramePacer::due(double nowMs, double captureMs) {
    constexpr double shrink = 0.25;
    constexpr double jump = 1000;
    if (!anchored_ || captureMs < lastCapture_ - 1 || captureMs - lastCapture_ > jump) {
        offset_ = nowMs + kStartDelayMs - captureMs;
        anchored_ = true;
        earliest_ = kMaxDelayMs;
        counted_ = 0;
    }
    lastCapture_ = captureMs;
    double due = captureMs + offset_;
    if (due < nowMs) {
        offset_ += nowMs - due;
        // A late frame needed all the delay there was: nothing is taken back in this window.
        earliest_ = 0;
        ++counted_;
        return nowMs;
    }
    if (due - nowMs > kMaxDelayMs) {
        offset_ -= due - nowMs - kMaxDelayMs;
        return nowMs + kMaxDelayMs;
    }
    if (due - nowMs > kStartDelayMs) {
        offset_ -= shrink;
        due -= shrink;
    }
    // At the start the keyframe and the decoder catching up make a few frames late, and each late
    // frame raises the delay; taken back 0.25 ms a frame, it kept the picture behind for ten
    // seconds. When every frame of a window had more time than the start delay, that surplus is
    // not needed for bunched frames and is taken back at once.
    earliest_ = std::min(earliest_, due - nowMs);
    if (++counted_ >= kWindow) {
        if (earliest_ > kStartDelayMs) {
            offset_ -= earliest_ - kStartDelayMs;
            due -= earliest_ - kStartDelayMs;
        }
        earliest_ = kMaxDelayMs;
        counted_ = 0;
    }
    return due;
}

Fit letterbox(int width, int height, int boxWidth, int boxHeight) {
    Fit fit;
    if (width <= 0 || height <= 0 || boxWidth <= 0 || boxHeight <= 0) {
        return fit;
    }
    const double scale = std::min(static_cast<double>(boxWidth) / width, static_cast<double>(boxHeight) / height);
    fit.width = std::max(2, static_cast<int>(width * scale) & ~1);
    fit.height = std::max(2, static_cast<int>(height * scale) & ~1);
    fit.x = ((boxWidth - fit.width) / 2) & ~1;
    fit.y = ((boxHeight - fit.height) / 2) & ~1;
    return fit;
}

}
