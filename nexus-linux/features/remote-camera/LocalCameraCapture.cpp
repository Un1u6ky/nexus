#include "LocalCameraCapture.hpp"

#include <QByteArray>
#include <QDir>
#include <QFile>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavdevice/avdevice.h>
#include <libavformat/avformat.h>
#include <libavutil/dict.h>
#include <libavutil/opt.h>
#include <libswscale/swscale.h>
}

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <linux/videodev2.h>
#include <memory>
#include <sys/ioctl.h>
#include <unistd.h>

namespace nexus {
namespace {

QString physicalCamera() {
    const QDir devices("/dev");
    for (const auto& name : devices.entryList({"video*"}, QDir::System, QDir::Name)) {
        const QString path = devices.filePath(name);
        const int fd = open(QFile::encodeName(path).constData(), O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) continue;
        v4l2_capability caps{};
        const bool queried = ioctl(fd, VIDIOC_QUERYCAP, &caps) == 0;
        close(fd);
        if (!queried) continue;
        const auto flags = caps.capabilities & V4L2_CAP_DEVICE_CAPS ? caps.device_caps : caps.capabilities;
        // Avoid feeding the Nexus virtual camera (or any v4l2loopback device) back to its sender.
        if ((flags & V4L2_CAP_VIDEO_CAPTURE) && std::strncmp(reinterpret_cast<const char*>(caps.driver), "v4l2 loopback", 13) != 0
            && std::strncmp(reinterpret_cast<const char*>(caps.driver), "v4l2loopback", 12) != 0) {
            return path;
        }
    }
    return {};
}

struct CameraResources {
    AVFormatContext* input = nullptr;
    AVCodecContext* decoder = nullptr;
    AVCodecContext* encoder = nullptr;
    AVPacket* packet = av_packet_alloc();
    AVPacket* encoded = av_packet_alloc();
    AVFrame* frame = av_frame_alloc();
    AVFrame* picture = av_frame_alloc();
    SwsContext* scale = nullptr;

    ~CameraResources() {
        avformat_close_input(&input);
        avcodec_free_context(&decoder);
        avcodec_free_context(&encoder);
        av_packet_free(&packet);
        av_packet_free(&encoded);
        av_frame_free(&frame);
        av_frame_free(&picture);
        sws_freeContext(scale);
    }
};

std::uint64_t nowUs() {
    return std::chrono::duration_cast<std::chrono::microseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count();
}

}

LocalCameraCapture::~LocalCameraCapture() { stop(); }

void LocalCameraCapture::start(int maxWidth, int maxHeight, int maxFps) {
    stop();
    running_.store(true);
    keyframe_.store(true);
    worker_ = std::thread([this, maxWidth, maxHeight, maxFps] {
        if (!capture(maxWidth, maxHeight, maxFps) && running_.load() && onFailed) {
            onFailed();
        }
    });
}

void LocalCameraCapture::stop() {
    running_.store(false);
    if (worker_.joinable()) worker_.join();
}

bool LocalCameraCapture::capture(int maxWidth, int maxHeight, int maxFps) {
    const QString device = physicalCamera();
    if (device.isEmpty()) return false;
    avdevice_register_all();
    const AVInputFormat* v4l2 = av_find_input_format("video4linux2");
    if (!v4l2) return false;

    CameraResources r;
    if (!r.packet || !r.encoded || !r.frame || !r.picture) return false;
    // MJPEG is commonly the highest-resolution USB webcam mode. If it is unavailable, try the
    // driver's native format; if the requested size or rate fails, let the driver choose them.
    const int requestedWidth = std::clamp(maxWidth, 2, 1920) & ~1;
    const int requestedHeight = std::clamp(maxHeight, 2, 1080) & ~1;
    const int requestedFps = std::clamp(maxFps, 1, 60);
    for (int attempt = 0; attempt < 3 && running_.load(); ++attempt) {
        r.input = avformat_alloc_context();
        if (!r.input) return false;
        r.input->flags |= AVFMT_FLAG_NONBLOCK;
        r.input->interrupt_callback = {[](void* opaque) -> int {
            return !static_cast<LocalCameraCapture*>(opaque)->running_.load();
        }, this};
        AVDictionary* options = nullptr;
        if (attempt < 2) {
            const auto size = QByteArray::number(requestedWidth) + "x" + QByteArray::number(requestedHeight);
            av_dict_set(&options, "video_size", size.constData(), 0);
            av_dict_set_int(&options, "framerate", requestedFps, 0);
            if (attempt == 0) av_dict_set(&options, "input_format", "mjpeg", 0);
        }
        const int opened = avformat_open_input(&r.input, QFile::encodeName(device).constData(), v4l2, &options);
        av_dict_free(&options);
        if (opened == 0) break;
        avformat_close_input(&r.input);
    }
    if (!r.input) return false;
    const int index = av_find_best_stream(r.input, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
    if (index < 0) return false;
    AVStream* stream = r.input->streams[index];
    const AVCodec* decoder = avcodec_find_decoder(stream->codecpar->codec_id);
    if (!decoder) return false;
    r.decoder = avcodec_alloc_context3(decoder);
    if (!r.decoder || avcodec_parameters_to_context(r.decoder, stream->codecpar) < 0
        || avcodec_open2(r.decoder, decoder, nullptr) < 0) return false;
    if (r.decoder->width <= 0 || r.decoder->height <= 0) return false;

    const double scale = std::min({1.0, static_cast<double>(std::clamp(maxWidth, 2, 1920)) / r.decoder->width,
        static_cast<double>(std::clamp(maxHeight, 2, 1080)) / r.decoder->height});
    const int width = std::max(2, static_cast<int>(r.decoder->width * scale) & ~1);
    const int height = std::max(2, static_cast<int>(r.decoder->height * scale) & ~1);
    const double inputFps = av_q2d(stream->avg_frame_rate.num ? stream->avg_frame_rate : stream->r_frame_rate);
    const int limit = std::clamp(maxFps, 1, 60);
    const bool knownFps = std::isfinite(inputFps) && inputFps > 0;
    const int fps = knownFps ? std::max(1, static_cast<int>(std::min(inputFps, static_cast<double>(limit)))) : std::min(30, limit);

    for (const char* name : {"libx264", "libopenh264"}) {
        const AVCodec* codec = avcodec_find_encoder_by_name(name);
        if (!codec) continue;
        r.encoder = avcodec_alloc_context3(codec);
        if (!r.encoder) continue;
        r.encoder->width = width;
        r.encoder->height = height;
        r.encoder->pix_fmt = AV_PIX_FMT_YUV420P;
        r.encoder->time_base = {1, fps};
        r.encoder->framerate = {fps, 1};
        r.encoder->bit_rate = 4000000;
        r.encoder->gop_size = fps * 2;
        r.encoder->max_b_frames = 0;
        if (std::strcmp(name, "libx264") == 0) {
            av_opt_set(r.encoder->priv_data, "preset", "ultrafast", 0);
            av_opt_set(r.encoder->priv_data, "tune", "zerolatency", 0);
            av_opt_set(r.encoder->priv_data, "x264-params", "repeat-headers=1:annexb=1", 0);
        }
        if (avcodec_open2(r.encoder, codec, nullptr) == 0) break;
        avcodec_free_context(&r.encoder);
    }
    if (!r.encoder) return false;

    r.picture->format = AV_PIX_FMT_YUV420P;
    r.picture->width = width;
    r.picture->height = height;
    if (av_frame_get_buffer(r.picture, 32) < 0) return false;

    bool announced = false;
    std::uint64_t nextFrame = 0;
    std::int64_t pts = 0;
    // Read without blocking shutdown. The decoder consumes all frames, while the encoder respects requested fps.
    while (running_.load()) {
        const int read = av_read_frame(r.input, r.packet);
        if (read == AVERROR(EAGAIN)) {
            std::this_thread::sleep_for(std::chrono::milliseconds(5));
            continue;
        }
        if (read < 0) return false;
        const bool video = r.packet->stream_index == index;
        const int sent = video ? avcodec_send_packet(r.decoder, r.packet) : 0;
        av_packet_unref(r.packet);
        if (!video || sent < 0) continue;

        while (running_.load() && avcodec_receive_frame(r.decoder, r.frame) == 0) {
            const auto timestamp = nowUs();
            if (!knownFps || inputFps > fps + 1) {
                const auto interval = 1000000u / fps;
                if (nextFrame && timestamp + 2000 < nextFrame) continue;
                nextFrame = !nextFrame || timestamp > nextFrame + interval ? timestamp + interval : nextFrame + interval;
            }
            r.scale = sws_getCachedContext(r.scale, r.frame->width, r.frame->height,
                static_cast<AVPixelFormat>(r.frame->format), width, height, AV_PIX_FMT_YUV420P,
                SWS_FAST_BILINEAR, nullptr, nullptr, nullptr);
            if (!r.scale || av_frame_make_writable(r.picture) < 0) return false;
            sws_scale(r.scale, r.frame->data, r.frame->linesize, 0, r.frame->height, r.picture->data, r.picture->linesize);
            r.picture->pts = pts++;
            r.picture->pict_type = keyframe_.exchange(false) ? AV_PICTURE_TYPE_I : AV_PICTURE_TYPE_NONE;
            if (avcodec_send_frame(r.encoder, r.picture) < 0) return false;
            while (avcodec_receive_packet(r.encoder, r.encoded) == 0) {
                if (!announced) {
                    announced = true;
                    if (onReady) onReady(width, height, fps);
                }
                if (onEncoded) onEncoded(r.encoded->data, r.encoded->size,
                    (r.encoded->flags & AV_PKT_FLAG_KEY) != 0, timestamp);
                av_packet_unref(r.encoded);
            }
        }
    }
    return true;
}

}
