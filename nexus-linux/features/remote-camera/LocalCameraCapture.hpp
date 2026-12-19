#pragma once

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <thread>

namespace nexus {

// Captures a physical V4L2 camera and sends H.264 Annex-B access units.
class LocalCameraCapture {
public:
    ~LocalCameraCapture();
    void start(int maxWidth, int maxHeight, int maxFps);
    void stop();
    void requestKeyframe() { keyframe_.store(true); }

    std::function<void(int width, int height, int fps)> onReady;
    std::function<void(const std::uint8_t*, std::size_t, bool, std::uint64_t)> onEncoded;
    std::function<void()> onFailed;

private:
    bool capture(int maxWidth, int maxHeight, int maxFps);
    std::thread worker_;
    std::atomic<bool> running_{false};
    std::atomic<bool> keyframe_{true};
};

}
