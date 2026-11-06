#pragma once

#include <cstdint>
#include <functional>
#include <vector>

struct pw_thread_loop;
struct pw_context;
struct pw_core;
struct pw_stream;
struct spa_pod;

namespace nexus {

struct ScreenFrame {
    int width = 0;
    int height = 0;
    int stride = 0;
    // AV_PIX_FMT_BGR0, RGB0, BGRA, or RGBA, as libavutil numbers them.
    int pixelFormat = 0;
    std::vector<std::uint8_t> pixels;
};

// The portal's monitor stream from PipeWire, in shared memory, as 32-bit pixels.
class ScreenStream {
public:
    ~ScreenStream();
    bool open(int fd, std::uint32_t node, int fps);
    void close();

    // Called on the PipeWire thread with each new picture.
    std::function<void(const std::uint8_t* pixels, int width, int height, int stride, int pixelFormat)> onFrame;

    static void changed(void* user, std::uint32_t id, const ::spa_pod* param);
    static void process(void* user);

private:
    pw_thread_loop* loop_ = nullptr;
    pw_context* context_ = nullptr;
    pw_core* core_ = nullptr;
    pw_stream* stream_ = nullptr;
    int width_ = 0;
    int height_ = 0;
    int pixelFormat_ = 0;
};

}
