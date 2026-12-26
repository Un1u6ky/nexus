#pragma once

#include "Packet.hpp"

#include <string>
#include <vector>

struct AVBufferRef;
struct AVCodecContext;
struct AVFrame;
struct AVPacket;
struct SwsContext;

namespace nexus {

// The size the screen is sent at: native, scaled to fit 3840×2160, even, as on Mac and Windows.
void encodedSize(int width, int height, int& outWidth, int& outHeight);

// HEVC through FFmpeg on any graphics card: NVENC on NVIDIA, VA-API on AMD and Intel,
// and x265 on the processor when neither opens. CBR 50 Mbit/s, no B-frames, a keyframe
// only at the start, on request, or about once an hour, BT.709 limited range.
class HevcEncoder {
public:
    static constexpr long kBitRate = 50'000'000;

    ~HevcEncoder();
    // h264 selects the browser's H.264 stream (2 s keyframes, 8 Mbit/s at 1080p60) instead of HEVC.
    bool open(int width, int height, int fps, bool h264 = false);
    // A decoded picture (software frame, any format sws_scale reads), scaled to the encoder's size.
    std::vector<Bytes> encodeFrame(const AVFrame* source, bool keyframe);
    // NVENC fed straight from the graphics card: CUDA NV12 pictures of this pool (GpuFrames).
    bool openCuda(int width, int height, int fps, AVBufferRef* frames, bool h264 = false);
    bool h264() const { return h264_; }
    // Open on this pool already.
    bool usesFrames(const AVBufferRef* frames) const;
    // Open for pictures on the card, not for pixels in memory.
    bool cuda() const { return cudaPool_ != nullptr; }
    void close();
    bool isOpen() const { return codec_ != nullptr; }
    const std::string& name() const { return name_; }
    int width() const { return width_; }
    int height() const { return height_; }

    // One screen picture in, Annex-B access units out. A keyframe carries VPS, SPS, and PPS.
    std::vector<Bytes> encode(const std::uint8_t* pixels, int width, int height, int stride, int pixelFormat, bool keyframe);
    // A picture already on the card, from the pool openCuda() took.
    std::vector<Bytes> encode(AVFrame* frame, bool keyframe);

private:
    bool tryOpen(const char* encoder, int width, int height, int fps, AVBufferRef* cudaFrames = nullptr);
    std::vector<Bytes> send(AVFrame* input);

    AVCodecContext* codec_ = nullptr;
    AVBufferRef* device_ = nullptr;
    const void* cudaPool_ = nullptr;
    AVFrame* frame_ = nullptr;
    AVFrame* hardware_ = nullptr;
    AVPacket* packet_ = nullptr;
    SwsContext* scale_ = nullptr;
    std::vector<SwsContext*> bands_;
    std::string name_;
    int width_ = 0;
    int height_ = 0;
    int softwareFormat_ = 0;
    std::int64_t pts_ = 0;
    bool h264_ = false;
    Bytes parameterSets_;
};

}
