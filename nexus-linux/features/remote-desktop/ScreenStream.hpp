#pragma once

#include "GpuFrames.hpp"

#include <cstdint>
#include <atomic>
#include <functional>
#include <memory>
#include <vector>

struct pw_thread_loop;
struct pw_context;
struct pw_core;
struct pw_stream;
struct pw_buffer;
struct spa_source;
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

// GNOME's monitor stream from PipeWire. The picture comes as a DMA-BUF when EGL can open one
// (GpuFrames), and as 32-bit pixels in shared memory otherwise. On NVIDIA, GNOME's shared-memory
// path read each picture back while it drew and gave a few pictures a second; the DMA-BUF path
// keeps up with the monitor.
class ScreenStream {
public:
    ~ScreenStream();
    // width and height name the size of a virtual monitor; zero takes the monitor's own size.
    bool open(int fd, std::uint32_t node, int fps, int width = 0, int height = 0);
    void close();
    // A new frame rate while the stream runs.
    void setRate(int fps);

    // Called on the PipeWire thread with each new picture in shared memory.
    std::function<void(const std::uint8_t* pixels, int width, int height, int stride, int pixelFormat)> onFrame;
    // Called on the PipeWire thread with each new picture on the graphics card. The buffer goes
    // back to GNOME when this returns. False means it could not be used; after a few of those in
    // a row the stream asks for shared memory instead.
    std::function<bool(const DmabufPicture& picture)> onDmabuf;
    // EGL for onDmabuf, used on the PipeWire thread only. Null while the stream is closed.
    GpuFrames* gpu() { return gpu_.get(); }
    // How the pictures come now, for the self-test line.
    bool dmabuf() const { return dmabuf_; }

    // The pointer on the shared monitor, in the picture's pixels. GNOME sends it apart from the
    // picture, so it moves while nothing else on the screen changes. Both are called on the PipeWire thread.
    std::function<void(int x, int y, bool visible)> onCursor;
    // A new pointer picture: BGRA, four bytes a pixel, not premultiplied.
    std::function<void(int width, int height, int hotX, int hotY, std::vector<std::uint8_t> pixels)> onCursorShape;

    static void changed(void* user, std::uint32_t id, const ::spa_pod* param);
    static void process(void* user);
    static void due(void* user, std::uint64_t expirations);
    static void kick(void* user, std::uint64_t expirations);
    static void removed(void* user, pw_buffer* buffer);

private:
    void cursor(pw_buffer* buffer);
    // The formats offered: DMA-BUF with the modifiers EGL takes, then shared memory.
    int formats(std::uint8_t* buffer, std::size_t size, int fps, const ::spa_pod** params, int most) const;
    const ::spa_pod* format(void* builder, int fps, std::uint32_t spaFormat, const std::vector<std::uint64_t>* modifiers) const;
    void deliver(pw_buffer* buffer, std::int64_t now);
    void fallBackToMemory();

    pw_thread_loop* loop_ = nullptr;
    pw_context* context_ = nullptr;
    pw_core* core_ = nullptr;
    pw_stream* stream_ = nullptr;
    int width_ = 0;
    int height_ = 0;
    int pixelFormat_ = 0;
    // The pace: GNOME is asked for twice the rate, because it drops a picture that comes a moment
    // early, and this keeps every picture that is due. One that came early waits here for its time.
    int askWidth_ = 0;
    int askHeight_ = 0;
    std::int64_t intervalNs_ = 0;
    std::int64_t dueNs_ = 0;
    pw_buffer* held_ = nullptr;
    spa_source* timer_ = nullptr;
    spa_source* kick_ = nullptr;
    int rate_ = 60;
    std::int64_t lastPictureNs_ = 0;
    std::uint32_t cursorId_ = 0;
    std::unique_ptr<GpuFrames> gpu_;
    // The 32-bit formats and the modifiers EGL takes for each; empty when the card is not used.
    std::vector<std::pair<std::uint32_t, std::vector<std::uint64_t>>> modifiers_;
    std::atomic<bool> dmabuf_{false};
    std::uint32_t spaFormat_ = 0;
    std::uint64_t modifier_ = 0;
    int failures_ = 0;
};

}
