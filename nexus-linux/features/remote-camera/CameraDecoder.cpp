#include "CameraDecoder.hpp"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/imgutils.h>
#include <libswscale/swscale.h>
}

#include <QDir>
#include <QFile>

#include <fcntl.h>
#include <linux/videodev2.h>
#include <sys/ioctl.h>
#include <unistd.h>

#include <cstring>

namespace nexus {
namespace {

QString loopbackPath() {
    const QDir dir("/sys/class/video4linux");
    for (const auto& entry : dir.entryList({"video*"}, QDir::Dirs | QDir::System)) {
        QFile name(dir.filePath(entry + "/name"));
        if (name.open(QIODevice::ReadOnly) && name.readAll().trimmed() == "Nexus Camera") {
            return "/dev/" + entry;
        }
    }
    return {};
}

}

LoopbackCamera::~LoopbackCamera() {
    if (fd_ >= 0) {
        ::close(fd_);
    }
}

bool LoopbackCamera::open() {
    if (fd_ >= 0) {
        return true;
    }
    const QString path = loopbackPath();
    if (path.isEmpty()) {
        return false;
    }
    fd_ = ::open(path.toLocal8Bit().constData(), O_RDWR | O_NONBLOCK | O_CLOEXEC);
    if (fd_ < 0) {
        return false;
    }
    v4l2_format format{};
    format.type = V4L2_BUF_TYPE_VIDEO_OUTPUT;
    format.fmt.pix.width = kWidth;
    format.fmt.pix.height = kHeight;
    format.fmt.pix.pixelformat = V4L2_PIX_FMT_YUV420;
    format.fmt.pix.field = V4L2_FIELD_NONE;
    format.fmt.pix.bytesperline = kWidth;
    format.fmt.pix.sizeimage = kWidth * kHeight * 3 / 2;
    format.fmt.pix.colorspace = V4L2_COLORSPACE_REC709;
    if (ioctl(fd_, VIDIOC_S_FMT, &format) < 0) {
        ::close(fd_);
        fd_ = -1;
        return false;
    }
    writeBlack();
    return true;
}

void LoopbackCamera::write(const std::vector<std::uint8_t>& frame) {
    if (fd_ >= 0) {
        const ssize_t written = ::write(fd_, frame.data(), frame.size());
        (void)written;
    }
}

void LoopbackCamera::writeBlack() {
    std::vector<std::uint8_t> black(kWidth * kHeight * 3 / 2, 128);
    std::memset(black.data(), 16, kWidth * kHeight);
    write(black);
}

CameraDecoder::CameraDecoder() {
    camera_.open();
    worker_ = std::thread([this] { run(); });
}

CameraDecoder::~CameraDecoder() {
    {
        std::lock_guard<std::mutex> guard(lock_);
        stopping_ = true;
    }
    wake_.notify_all();
    worker_.join();
    close();
}

void CameraDecoder::push(const std::uint8_t* data, std::size_t size, bool keyframe, std::uint64_t timestampUs) {
    {
        std::lock_guard<std::mutex> guard(lock_);
        // Until a keyframe, the frames have nothing to stand on: they would come out as smeared blocks.
        if (!keyed_ && !keyframe) {
            return;
        }
        keyed_ = true;
        // Every frame is decoded, because the next ones are drawn from it: dropping some made the
        // picture smear until the next keyframe, ten seconds later on Android. A slow decode catches
        // up by not showing frames while three or more wait. Far behind, the waiting frames go
        // only from a keyframe on.
        if (keyframe && queue_.size() > 30) {
            queue_.clear();
        }
        queue_.push_back({std::vector<std::uint8_t>(data, data + size), keyframe, timestampUs});
    }
    wake_.notify_one();
}

void CameraDecoder::reset() {
    {
        std::lock_guard<std::mutex> guard(lock_);
        queue_.clear();
        resetting_ = true;
        keyed_ = false;
    }
    wake_.notify_one();
}

void CameraDecoder::blank() {
    {
        std::lock_guard<std::mutex> guard(lock_);
        blanking_ = true;
    }
    wake_.notify_one();
}

void CameraDecoder::run() {
    while (true) {
        Unit unit;
        bool reset = false;
        bool behind = false;
        {
            std::unique_lock<std::mutex> guard(lock_);
            wake_.wait(guard, [this] { return stopping_ || resetting_ || blanking_ || !queue_.empty(); });
            if (stopping_) {
                return;
            }
            if (blanking_ && !resetting_ && queue_.empty()) {
                blanking_ = false;
                guard.unlock();
                camera_.writeBlack();
                continue;
            }
            blanking_ = false;
            reset = resetting_;
            resetting_ = false;
            if (!reset) {
                unit = std::move(queue_.front());
                queue_.pop_front();
                // Frames come over TCP in small bunches, so one or two waiting is normal: those are
                // all shown, and the pacer spreads them out. Only a real backlog skips the showing.
                behind = queue_.size() >= 3;
            }
        }
        if (reset) {
            close();
            camera_.writeBlack();
            continue;
        }
        decode(unit, !behind);
    }
}

void CameraDecoder::decode(const Unit& unit, bool show) {
    if (codec_ == nullptr) {
        const AVCodec* decoder = avcodec_find_decoder(AV_CODEC_ID_H264);
        if (decoder == nullptr) {
            return;
        }
        codec_ = avcodec_alloc_context3(decoder);
        codec_->flags |= AV_CODEC_FLAG_LOW_DELAY;
        // FFmpeg hands out pictures it patched over a missing reference unless told not to.
        codec_->flags &= ~AV_CODEC_FLAG_OUTPUT_CORRUPT;
        codec_->flags2 &= ~AV_CODEC_FLAG2_SHOW_ALL;
        codec_->thread_count = 4;
        codec_->thread_type = FF_THREAD_SLICE;
        if (avcodec_open2(codec_, decoder, nullptr) < 0) {
            avcodec_free_context(&codec_);
            return;
        }
        frame_ = av_frame_alloc();
        packet_ = av_packet_alloc();
    }
    av_new_packet(packet_, static_cast<int>(unit.bytes.size()));
    std::memcpy(packet_->data, unit.bytes.data(), unit.bytes.size());
    if (unit.keyframe) {
        packet_->flags |= AV_PKT_FLAG_KEY;
    }
    packet_->pts = static_cast<std::int64_t>(unit.timestampUs);
    if (avcodec_send_packet(codec_, packet_) >= 0) {
        while (avcodec_receive_frame(codec_, frame_) >= 0) {
            // A picture patched over a lost piece is not shown; the next good one is.
            if (frame_->decode_error_flags != 0 || (frame_->flags & AV_FRAME_FLAG_CORRUPT)) {
                continue;
            }
            if (show) {
                deliver(frame_, unit.timestampUs);
            }
        }
    }
    av_packet_unref(packet_);
}

void CameraDecoder::deliver(AVFrame* frame, std::uint64_t timestampUs) {
    const auto format = static_cast<AVPixelFormat>(frame->format);
    if (camera_.isOpen() || camera_.open()) {
        const Fit fit = letterbox(frame->width, frame->height, LoopbackCamera::kWidth, LoopbackCamera::kHeight);
        toCamera_ = sws_getCachedContext(toCamera_, frame->width, frame->height, format, fit.width, fit.height, AV_PIX_FMT_YUV420P, SWS_BILINEAR, nullptr, nullptr, nullptr);
        constexpr int w = LoopbackCamera::kWidth;
        constexpr int h = LoopbackCamera::kHeight;
        if (canvas_.size() != static_cast<std::size_t>(w * h * 3 / 2)) {
            canvas_.assign(w * h * 3 / 2, 128);
            std::memset(canvas_.data(), 16, w * h);
        }
        std::uint8_t* planes[3] = {
            canvas_.data() + fit.y * w + fit.x,
            canvas_.data() + w * h + (fit.y / 2) * (w / 2) + fit.x / 2,
            canvas_.data() + w * h + (w / 2) * (h / 2) + (fit.y / 2) * (w / 2) + fit.x / 2,
        };
        const int strides[3] = {w, w / 2, w / 2};
        if (toCamera_ != nullptr) {
            sws_scale(toCamera_, frame->data, frame->linesize, 0, frame->height, planes, strides);
            camera_.write(canvas_);
        }
    }
    if (preview_.load() && onPreview) {
        const Fit fit = letterbox(frame->width, frame->height, 960, 960);
        toPreview_ = sws_getCachedContext(toPreview_, frame->width, frame->height, format, fit.width, fit.height, AV_PIX_FMT_BGRA, SWS_BILINEAR, nullptr, nullptr, nullptr);
        if (toPreview_ != nullptr) {
            QImage image(fit.width, fit.height, QImage::Format_ARGB32);
            std::uint8_t* planes[1] = {image.bits()};
            const int strides[1] = {static_cast<int>(image.bytesPerLine())};
            sws_scale(toPreview_, frame->data, frame->linesize, 0, frame->height, planes, strides);
            onPreview(image, timestampUs / 1000.0);
        }
    }
}

void CameraDecoder::close() {
    if (codec_ != nullptr) {
        avcodec_free_context(&codec_);
    }
    if (frame_ != nullptr) {
        av_frame_free(&frame_);
    }
    if (packet_ != nullptr) {
        av_packet_free(&packet_);
    }
    sws_freeContext(toCamera_);
    sws_freeContext(toPreview_);
    toCamera_ = nullptr;
    toPreview_ = nullptr;
}

}
