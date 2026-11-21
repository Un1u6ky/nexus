#pragma once

#include <cstdint>
#include <memory>
#include <vector>

struct AVBufferRef;
struct AVFrame;

namespace nexus {

// One screen picture that GNOME left on the graphics card (a DMA-BUF), as PipeWire hands it over.
struct DmabufPicture {
    struct Plane {
        int fd = -1;
        std::uint32_t offset = 0;
        std::uint32_t stride = 0;
    };
    int width = 0;
    int height = 0;
    // A DRM fourcc, such as XR24 for BGRx.
    std::uint32_t fourcc = 0;
    std::uint64_t modifier = 0;
    int planeCount = 0;
    Plane planes[4];
};

// Takes the screen from the graphics card the way Sunshine and OBS do. GNOME copies its picture
// into a DMA-BUF instead of reading it back into memory (which on NVIDIA held the stream to a
// few pictures a second); EGL opens that buffer as a texture, a shader turns it into BT.709
// limited-range NV12 at the size the encoder wants, and CUDA hands the two planes to NVENC
// without the pixels ever reaching the processor. Without CUDA (AMD, Intel) the picture is read
// back as BGRA for the encoder's own path.
//
// EGL, GL, and CUDA are loaded at run time, so the app builds and starts without their headers
// and still shares through shared memory when none of them is there.
//
// Everything but the constructor runs on one thread: the PipeWire thread of the stream.
class GpuFrames {
public:
    GpuFrames();
    ~GpuFrames();
    GpuFrames(const GpuFrames&) = delete;
    GpuFrames& operator=(const GpuFrames&) = delete;

    // EGL opened and can import DMA-BUFs.
    bool ready() const;
    // The modifiers EGL can sample for this fourcc as a normal texture.
    std::vector<std::uint64_t> modifiers(std::uint32_t fourcc) const;
    // CUDA is there, so NV12 can go to NVENC on the card.
    bool cudaReady() const;

    // The picture as CUDA NV12 of outWidth × outHeight (even), from a pool that NVENC can take
    // as its hw_frames_ctx (frame->hw_frames_ctx). Null when it could not be done.
    AVFrame* toCuda(const DmabufPicture& picture, int outWidth, int outHeight);
    // The picture in memory, BGRA, four bytes a pixel, rows of width × 4.
    bool toMemory(const DmabufPicture& picture, std::vector<std::uint8_t>& bgra);
    // PipeWire took its buffers back: textures made from their file descriptors are dropped.
    void forget();

    struct State;

private:
    std::unique_ptr<State> state_;
};
}
