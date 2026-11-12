#pragma once

#include "AnnexB.hpp"

#include <QImage>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <mutex>
#include <thread>
#include <vector>

struct AVCodecContext;
struct AVFrame;
struct AVPacket;
struct SwsContext;

namespace nexus {

// "Nexus Camera": a v4l2loopback device that every app sees as a camera.
class LoopbackCamera {
public:
    static constexpr int kWidth = 1920;
    static constexpr int kHeight = 1080;

    ~LoopbackCamera();
    // Finds the device named Nexus Camera and sets its format. False when it is not installed.
    bool open();
    bool isOpen() const { return fd_ >= 0; }
    // One I420 frame of kWidth × kHeight.
    void write(const std::vector<std::uint8_t>& frame);
    void writeBlack();

private:
    int fd_ = -1;
};

// Decodes the phone's H.264 off the media thread. Every frame goes to the loopback camera;
// while the preview is on, a scaled copy goes to onPreview with the time it should show.
class CameraDecoder {
public:
    CameraDecoder();
    ~CameraDecoder();

    void push(const std::uint8_t* data, std::size_t size, bool keyframe, std::uint64_t timestampUs);
    void reset();
    // Shows black in Nexus Camera without dropping the decoder, when frames stop coming.
    void blank();
    void setPreview(bool on) { preview_.store(on); }
    bool cameraInstalled() const { return camera_.isOpen(); }

    std::function<void(QImage image, double captureMs)> onPreview;

private:
    struct Unit {
        std::vector<std::uint8_t> bytes;
        bool keyframe = false;
        std::uint64_t timestampUs = 0;
    };

    void run();
    // show is false while newer frames wait: the picture is decoded for the ones after it, not shown.
    void decode(const Unit& unit, bool show);
    void deliver(AVFrame* frame, std::uint64_t timestampUs);
    void close();

    std::thread worker_;
    std::mutex lock_;
    std::condition_variable wake_;
    std::deque<Unit> queue_;
    bool stopping_ = false;
    bool resetting_ = false;
    bool blanking_ = false;
    // A keyframe came since the start or the last reset.
    bool keyed_ = false;
    std::atomic<bool> preview_{false};
    AVCodecContext* codec_ = nullptr;
    AVFrame* frame_ = nullptr;
    AVPacket* packet_ = nullptr;
    SwsContext* toCamera_ = nullptr;
    SwsContext* toPreview_ = nullptr;
    LoopbackCamera camera_;
    std::vector<std::uint8_t> canvas_;
};

}
