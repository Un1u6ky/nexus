#include "ScreenStream.hpp"

extern "C" {
#include <libavutil/pixfmt.h>
}

#include <pipewire/pipewire.h>
#include <spa/param/video/format-utils.h>
#include <spa/param/buffers.h>
#include <spa/debug/types.h>

namespace nexus {
namespace {

int avFormat(std::uint32_t spa) {
    switch (spa) {
    case SPA_VIDEO_FORMAT_BGRx: return AV_PIX_FMT_BGR0;
    case SPA_VIDEO_FORMAT_RGBx: return AV_PIX_FMT_RGB0;
    case SPA_VIDEO_FORMAT_BGRA: return AV_PIX_FMT_BGRA;
    case SPA_VIDEO_FORMAT_RGBA: return AV_PIX_FMT_RGBA;
    case SPA_VIDEO_FORMAT_xRGB: return AV_PIX_FMT_0RGB;
    case SPA_VIDEO_FORMAT_xBGR: return AV_PIX_FMT_0BGR;
    default: return AV_PIX_FMT_NONE;
    }
}

}

ScreenStream::~ScreenStream() {
    close();
}

void ScreenStream::changed(void* user, std::uint32_t id, const spa_pod* param) {
    auto* self = static_cast<ScreenStream*>(user);
    if (param == nullptr || id != SPA_PARAM_Format) {
        return;
    }
    spa_video_info_raw info{};
    if (spa_format_video_raw_parse(param, &info) < 0) {
        return;
    }
    self->width_ = static_cast<int>(info.size.width);
    self->height_ = static_cast<int>(info.size.height);
    self->pixelFormat_ = avFormat(info.format);
    // Shared memory only: the encoder reads the pixels on the CPU.
    std::uint8_t buffer[1024];
    spa_pod_builder builder = SPA_POD_BUILDER_INIT(buffer, sizeof buffer);
    const spa_pod* params[1] = {static_cast<const spa_pod*>(spa_pod_builder_add_object(&builder,
        SPA_TYPE_OBJECT_ParamBuffers, SPA_PARAM_Buffers,
        SPA_PARAM_BUFFERS_buffers, SPA_POD_CHOICE_RANGE_Int(4, 2, 8),
        SPA_PARAM_BUFFERS_dataType, SPA_POD_CHOICE_FLAGS_Int((1 << SPA_DATA_MemPtr) | (1 << SPA_DATA_MemFd))))};
    pw_stream_update_params(self->stream_, params, 1);
}

void ScreenStream::process(void* user) {
    auto* self = static_cast<ScreenStream*>(user);
    pw_buffer* newest = nullptr;
    while (pw_buffer* buffer = pw_stream_dequeue_buffer(self->stream_)) {
        if (newest != nullptr) {
            pw_stream_queue_buffer(self->stream_, newest);
        }
        newest = buffer;
    }
    if (newest == nullptr) {
        return;
    }
    spa_buffer* data = newest->buffer;
    const spa_data& plane = data->datas[0];
    if (plane.data != nullptr && plane.chunk != nullptr && plane.chunk->size > 0 && self->pixelFormat_ != AV_PIX_FMT_NONE && self->onFrame) {
        const int stride = plane.chunk->stride > 0 ? plane.chunk->stride : self->width_ * 4;
        const auto* pixels = static_cast<const std::uint8_t*>(plane.data) + plane.chunk->offset;
        self->onFrame(pixels, self->width_, self->height_, stride, self->pixelFormat_);
    }
    pw_stream_queue_buffer(self->stream_, newest);
}

bool ScreenStream::open(int fd, std::uint32_t node, int fps) {
    close();
    pw_init(nullptr, nullptr);
    loop_ = pw_thread_loop_new("nexus-screen", nullptr);
    if (loop_ == nullptr) {
        return false;
    }
    pw_thread_loop_lock(loop_);
    context_ = pw_context_new(pw_thread_loop_get_loop(loop_), nullptr, 0);
    // fd 0 means the user's own PipeWire daemon (Mutter's stream); a portal hands its own fd.
    core_ = context_ == nullptr ? nullptr : fd > 0 ? pw_context_connect_fd(context_, fd, nullptr, 0) : pw_context_connect(context_, nullptr, 0);
    if (core_ == nullptr) {
        pw_thread_loop_unlock(loop_);
        close();
        return false;
    }
    static pw_stream_events events = [] {
        pw_stream_events value{};
        value.version = PW_VERSION_STREAM_EVENTS;
        value.param_changed = &ScreenStream::changed;
        value.process = &ScreenStream::process;
        return value;
    }();
    stream_ = pw_stream_new(core_, "Nexus screen", pw_properties_new(PW_KEY_MEDIA_TYPE, "Video", PW_KEY_MEDIA_CATEGORY, "Capture", PW_KEY_MEDIA_ROLE, "Screen", nullptr));
    static spa_hook listener;
    pw_stream_add_listener(stream_, &listener, &events, this);
    std::uint8_t buffer[1024];
    spa_pod_builder builder = SPA_POD_BUILDER_INIT(buffer, sizeof buffer);
    const spa_rectangle defaultSize = SPA_RECTANGLE(1920, 1080);
    const spa_rectangle minSize = SPA_RECTANGLE(1, 1);
    const spa_rectangle maxSize = SPA_RECTANGLE(8192, 8192);
    const spa_fraction rate = SPA_FRACTION(static_cast<std::uint32_t>(fps), 1);
    const spa_fraction minRate = SPA_FRACTION(0, 1);
    const spa_fraction maxRate = SPA_FRACTION(static_cast<std::uint32_t>(fps), 1);
    const spa_pod* params[1] = {static_cast<const spa_pod*>(spa_pod_builder_add_object(&builder,
        SPA_TYPE_OBJECT_Format, SPA_PARAM_EnumFormat,
        SPA_FORMAT_mediaType, SPA_POD_Id(SPA_MEDIA_TYPE_video),
        SPA_FORMAT_mediaSubtype, SPA_POD_Id(SPA_MEDIA_SUBTYPE_raw),
        SPA_FORMAT_VIDEO_format, SPA_POD_CHOICE_ENUM_Id(5, SPA_VIDEO_FORMAT_BGRx, SPA_VIDEO_FORMAT_BGRx, SPA_VIDEO_FORMAT_RGBx, SPA_VIDEO_FORMAT_BGRA, SPA_VIDEO_FORMAT_RGBA),
        SPA_FORMAT_VIDEO_size, SPA_POD_CHOICE_RANGE_Rectangle(&defaultSize, &minSize, &maxSize),
        SPA_FORMAT_VIDEO_framerate, SPA_POD_Fraction(&minRate),
        SPA_FORMAT_VIDEO_maxFramerate, SPA_POD_CHOICE_RANGE_Fraction(&rate, &minRate, &maxRate)))};
    const int result = pw_stream_connect(stream_, PW_DIRECTION_INPUT, node, static_cast<pw_stream_flags>(PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS), params, 1);
    pw_thread_loop_unlock(loop_);
    if (result < 0) {
        close();
        return false;
    }
    return pw_thread_loop_start(loop_) == 0;
}

void ScreenStream::close() {
    if (loop_ == nullptr) {
        return;
    }
    pw_thread_loop_stop(loop_);
    if (stream_ != nullptr) {
        pw_stream_destroy(stream_);
        stream_ = nullptr;
    }
    if (core_ != nullptr) {
        pw_core_disconnect(core_);
        core_ = nullptr;
    }
    if (context_ != nullptr) {
        pw_context_destroy(context_);
        context_ = nullptr;
    }
    pw_thread_loop_destroy(loop_);
    loop_ = nullptr;
}

}
