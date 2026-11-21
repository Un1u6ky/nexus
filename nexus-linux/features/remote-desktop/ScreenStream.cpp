#include "ScreenStream.hpp"

#include "CaptureFormat.hpp"

extern "C" {
#include <libavutil/pixfmt.h>
}

#include <pipewire/pipewire.h>
#include <spa/buffer/meta.h>
#include <spa/param/video/format-utils.h>
#include <spa/param/buffers.h>
#include <spa/debug/types.h>
#include <spa/pod/builder.h>

#include <algorithm>
#include <cstdio>
#include <ctime>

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

std::int64_t monotonicNs() {
    timespec now{};
    clock_gettime(CLOCK_MONOTONIC, &now);
    return static_cast<std::int64_t>(now.tv_sec) * 1'000'000'000LL + now.tv_nsec;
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
    const spa_pod_prop* modifier = spa_pod_find_prop(param, nullptr, SPA_FORMAT_VIDEO_modifier);
    // GNOME first answers with the whole list of modifiers and picks one itself; the buffers
    // come with the format it sends after that.
    if (modifier != nullptr && (modifier->flags & SPA_POD_PROP_FLAG_DONT_FIXATE) != 0) {
        return;
    }
    self->width_ = static_cast<int>(info.size.width);
    self->height_ = static_cast<int>(info.size.height);
    self->pixelFormat_ = avFormat(info.format);
    self->spaFormat_ = info.format;
    self->dmabuf_ = modifier != nullptr;
    self->modifier_ = info.modifier;
    std::fprintf(stderr, "Remote desktop: screen %dx%d in %s\n", self->width_, self->height_, self->dmabuf_ ? "DMA-BUF" : "shared memory");
    std::uint8_t buffer[1024];
    spa_pod_builder builder = SPA_POD_BUILDER_INIT(buffer, sizeof buffer);
    const auto cursorSize = [](int side) { return static_cast<int>(sizeof(spa_meta_cursor) + sizeof(spa_meta_bitmap)) + side * side * 4; };
    const int types = self->dmabuf_ ? 1 << SPA_DATA_DmaBuf : (1 << SPA_DATA_MemPtr) | (1 << SPA_DATA_MemFd);
    const spa_pod* params[2] = {
        static_cast<const spa_pod*>(spa_pod_builder_add_object(&builder,
            SPA_TYPE_OBJECT_ParamBuffers, SPA_PARAM_Buffers,
            SPA_PARAM_BUFFERS_buffers, SPA_POD_CHOICE_RANGE_Int(4, 2, 8),
            SPA_PARAM_BUFFERS_dataType, SPA_POD_CHOICE_FLAGS_Int(types))),
        // The pointer comes with the buffers as its place and, when it changes, its picture.
        static_cast<const spa_pod*>(spa_pod_builder_add_object(&builder,
            SPA_TYPE_OBJECT_ParamMeta, SPA_PARAM_Meta,
            SPA_PARAM_META_type, SPA_POD_Id(SPA_META_Cursor),
            SPA_PARAM_META_size, SPA_POD_CHOICE_RANGE_Int(cursorSize(64), cursorSize(1), cursorSize(384))))};
    pw_stream_update_params(self->stream_, params, 2);
}

void ScreenStream::process(void* user) {
    auto* self = static_cast<ScreenStream*>(user);
    pw_buffer* newest = nullptr;
    while (pw_buffer* buffer = pw_stream_dequeue_buffer(self->stream_)) {
        // Every buffer may move the pointer; one that only does that carries no picture.
        self->cursor(buffer);
        const spa_data& plane = buffer->buffer->datas[0];
        // GNOME marks a buffer that only moved the pointer as corrupted, with no size.
        const bool empty = plane.chunk == nullptr || (plane.chunk->flags & SPA_CHUNK_FLAG_CORRUPTED) != 0
            || (plane.type != SPA_DATA_DmaBuf && (plane.data == nullptr || plane.chunk->size == 0));
        if (empty) {
            pw_stream_queue_buffer(self->stream_, buffer);
            continue;
        }
        if (newest != nullptr) {
            pw_stream_queue_buffer(self->stream_, newest);
        }
        newest = buffer;
    }
    if (newest == nullptr) {
        return;
    }
    // A newer picture replaces the one that was waiting for its time.
    if (self->held_ != nullptr) {
        pw_stream_queue_buffer(self->stream_, self->held_);
        self->held_ = nullptr;
    }
    const std::int64_t now = monotonicNs();
    if (self->dueNs_ != 0 && now < self->dueNs_ - self->intervalNs_ / 8) {
        self->held_ = newest;
        timespec wait{};
        const std::int64_t left = self->dueNs_ - now;
        wait.tv_sec = left / 1'000'000'000LL;
        wait.tv_nsec = left % 1'000'000'000LL;
        pw_loop_update_timer(pw_thread_loop_get_loop(self->loop_), self->timer_, &wait, nullptr, false);
        return;
    }
    self->deliver(newest, now);
}

// The time of a picture that came early has come and no newer one replaced it.
void ScreenStream::due(void* user, std::uint64_t) {
    auto* self = static_cast<ScreenStream*>(user);
    if (self->held_ != nullptr) {
        pw_buffer* buffer = self->held_;
        self->held_ = nullptr;
        self->deliver(buffer, monotonicNs());
    }
}

// A new format or buffer count frees the old buffers; the one waiting for its time goes with them,
// and so do the textures made from their file descriptors, which may be handed out again.
void ScreenStream::removed(void* user, pw_buffer* buffer) {
    auto* self = static_cast<ScreenStream*>(user);
    if (self->held_ == buffer) {
        self->held_ = nullptr;
    }
    if (self->gpu_) {
        self->gpu_->forget();
    }
}

// GNOME at times stops sending pictures, at the start of a stream or after a new frame rate, until
// the stream agrees on its format again. While no picture came for two seconds, the format is asked
// for again. On a screen that does not change that brings one picture every two seconds, no more.
void ScreenStream::kick(void* user, std::uint64_t) {
    auto* self = static_cast<ScreenStream*>(user);
    if (self->stream_ == nullptr) {
        return;
    }
    if (monotonicNs() - self->lastPictureNs_ >= 2'000'000'000LL) {
        self->lastPictureNs_ = monotonicNs();
        std::uint8_t buffer[8192];
        const spa_pod* params[8];
        const int count = self->formats(buffer, sizeof buffer, self->rate_, params, 8);
        pw_stream_update_params(self->stream_, params, static_cast<std::uint32_t>(count));
    }
}

void ScreenStream::deliver(pw_buffer* buffer, std::int64_t now) {
    lastPictureNs_ = now;
    // The next one is due one interval after this one was, so the rate holds on average; after a
    // still screen the count starts again.
    dueNs_ = dueNs_ == 0 || now - dueNs_ > intervalNs_ ? now + intervalNs_ : dueNs_ + intervalNs_;
    const spa_data& plane = buffer->buffer->datas[0];
    if (plane.type == SPA_DATA_DmaBuf) {
        DmabufPicture picture;
        picture.width = width_;
        picture.height = height_;
        picture.fourcc = drmFourcc(spaFormat_);
        picture.modifier = modifier_;
        picture.planeCount = static_cast<int>(std::min<std::uint32_t>(buffer->buffer->n_datas, 4));
        for (int index = 0; index < picture.planeCount; ++index) {
            const spa_data& data = buffer->buffer->datas[index];
            picture.planes[index].fd = static_cast<int>(data.fd);
            picture.planes[index].offset = data.chunk->offset;
            picture.planes[index].stride = static_cast<std::uint32_t>(data.chunk->stride);
        }
        const bool used = onDmabuf && picture.fourcc != 0 && onDmabuf(picture);
        pw_stream_queue_buffer(stream_, buffer);
        failures_ = used ? 0 : failures_ + 1;
        if (failures_ >= 3) {
            fallBackToMemory();
        }
        return;
    }
    if (pixelFormat_ != AV_PIX_FMT_NONE && onFrame) {
        const int stride = plane.chunk->stride > 0 ? plane.chunk->stride : width_ * 4;
        const auto* pixels = static_cast<const std::uint8_t*>(plane.data) + plane.chunk->offset;
        onFrame(pixels, width_, height_, stride, pixelFormat_);
    }
    pw_stream_queue_buffer(stream_, buffer);
}

// Buffers from the card that do not open (another card drew them, or the driver says no): the
// stream goes on in shared memory, as before there was a DMA-BUF path.
void ScreenStream::fallBackToMemory() {
    std::fprintf(stderr, "Remote desktop: the screen buffers could not be used on the graphics card; using shared memory\n");
    failures_ = 0;
    modifiers_.clear();
    std::uint8_t buffer[8192];
    const spa_pod* params[8];
    const int count = formats(buffer, sizeof buffer, rate_, params, 8);
    pw_stream_update_params(stream_, params, static_cast<std::uint32_t>(count));
}

void ScreenStream::cursor(pw_buffer* buffer) {
    const auto* meta = static_cast<const spa_meta_cursor*>(spa_buffer_find_meta_data(buffer->buffer, SPA_META_Cursor, sizeof(spa_meta_cursor)));
    if (meta == nullptr || !spa_meta_cursor_is_valid(meta)) {
        return;
    }
    bool visible = true;
    if (meta->bitmap_offset >= sizeof(spa_meta_cursor)) {
        const auto* bitmap = SPA_PTROFF(meta, meta->bitmap_offset, const spa_meta_bitmap);
        const int width = static_cast<int>(bitmap->size.width);
        const int height = static_cast<int>(bitmap->size.height);
        // An empty picture is a hidden pointer.
        visible = width > 0 && height > 0;
        const bool rgb = bitmap->format == SPA_VIDEO_FORMAT_RGBA || bitmap->format == SPA_VIDEO_FORMAT_RGBx;
        const bool bgr = bitmap->format == SPA_VIDEO_FORMAT_BGRA || bitmap->format == SPA_VIDEO_FORMAT_BGRx;
        if (visible && (rgb || bgr) && width <= 512 && height <= 512 && bitmap->offset >= sizeof(spa_meta_bitmap) && onCursorShape) {
            const auto* source = SPA_PTROFF(bitmap, bitmap->offset, const std::uint8_t);
            const int stride = bitmap->stride > 0 ? bitmap->stride : width * 4;
            const bool opaque = bitmap->format == SPA_VIDEO_FORMAT_RGBx || bitmap->format == SPA_VIDEO_FORMAT_BGRx;
            std::vector<std::uint8_t> pixels(static_cast<std::size_t>(width) * height * 4);
            for (int y = 0; y < height; ++y) {
                const std::uint8_t* from = source + static_cast<std::size_t>(y) * stride;
                std::uint8_t* to = pixels.data() + static_cast<std::size_t>(y) * width * 4;
                for (int x = 0; x < width; ++x, from += 4, to += 4) {
                    const std::uint8_t alpha = opaque ? 255 : from[3];
                    // GNOME's picture is premultiplied; the viewers take plain colour.
                    const auto plain = [alpha](std::uint8_t value) { return alpha == 0 ? std::uint8_t(0) : static_cast<std::uint8_t>(std::min(255, value * 255 / alpha)); };
                    to[0] = plain(rgb ? from[2] : from[0]);
                    to[1] = plain(from[1]);
                    to[2] = plain(rgb ? from[0] : from[2]);
                    to[3] = alpha;
                }
            }
            onCursorShape(width, height, meta->hotspot.x, meta->hotspot.y, std::move(pixels));
        }
    }
    cursorId_ = meta->id;
    if (onCursor) {
        onCursor(meta->position.x, meta->position.y, visible);
    }
}

bool ScreenStream::open(int fd, std::uint32_t node, int fps, int width, int height) {
    close();
    pw_init(nullptr, nullptr);
    // EGL opens here and moves to the PipeWire thread with the first picture.
    gpu_ = std::make_unique<GpuFrames>();
    modifiers_.clear();
    if (gpu_->ready()) {
        // BGRx first: GNOME draws in it.
        for (const std::uint32_t spa : {SPA_VIDEO_FORMAT_BGRx, SPA_VIDEO_FORMAT_BGRA, SPA_VIDEO_FORMAT_RGBx, SPA_VIDEO_FORMAT_RGBA}) {
            auto list = gpu_->modifiers(drmFourcc(spa));
            if (!list.empty()) modifiers_.emplace_back(spa, std::move(list));
        }
    }
    failures_ = 0;
    dmabuf_ = false;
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
        value.remove_buffer = &ScreenStream::removed;
        return value;
    }();
    stream_ = pw_stream_new(core_, "Nexus screen", pw_properties_new(PW_KEY_MEDIA_TYPE, "Video", PW_KEY_MEDIA_CATEGORY, "Capture", PW_KEY_MEDIA_ROLE, "Screen", nullptr));
    static spa_hook listener;
    pw_stream_add_listener(stream_, &listener, &events, this);
    width_ = 0;
    height_ = 0;
    askWidth_ = width;
    askHeight_ = height;
    intervalNs_ = 1'000'000'000LL / std::max(1, fps);
    rate_ = fps;
    dueNs_ = 0;
    lastPictureNs_ = monotonicNs();
    timer_ = pw_loop_add_timer(pw_thread_loop_get_loop(loop_), &ScreenStream::due, this);
    kick_ = pw_loop_add_timer(pw_thread_loop_get_loop(loop_), &ScreenStream::kick, this);
    timespec second{1, 0};
    pw_loop_update_timer(pw_thread_loop_get_loop(loop_), kick_, &second, &second, false);
    std::uint8_t buffer[8192];
    const spa_pod* params[8];
    const int count = formats(buffer, sizeof buffer, fps, params, 8);
    const int result = pw_stream_connect(stream_, PW_DIRECTION_INPUT, node, static_cast<pw_stream_flags>(PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS), params, static_cast<std::uint32_t>(count));
    pw_thread_loop_unlock(loop_);
    if (result < 0) {
        close();
        return false;
    }
    return pw_thread_loop_start(loop_) == 0;
}

int ScreenStream::formats(std::uint8_t* buffer, std::size_t size, int fps, const spa_pod** params, int most) const {
    spa_pod_builder builder = SPA_POD_BUILDER_INIT(buffer, static_cast<std::uint32_t>(size));
    int count = 0;
    for (const auto& [spa, list] : modifiers_) {
        if (count + 1 >= most) break;
        params[count++] = format(&builder, fps, spa, &list);
    }
    params[count++] = format(&builder, fps, 0, nullptr);
    return count;
}

const spa_pod* ScreenStream::format(void* opaque, int fps, std::uint32_t spaFormat, const std::vector<std::uint64_t>* modifiers) const {
    auto* builder = static_cast<spa_pod_builder*>(opaque);
    // A virtual monitor takes the size the stream asks for, so the range is that one size.
    const bool sized = askWidth_ > 0 && askHeight_ > 0;
    const spa_rectangle defaultSize = sized ? SPA_RECTANGLE(static_cast<std::uint32_t>(askWidth_), static_cast<std::uint32_t>(askHeight_)) : SPA_RECTANGLE(1920, 1080);
    const spa_rectangle minSize = sized ? defaultSize : SPA_RECTANGLE(1, 1);
    const spa_rectangle maxSize = sized ? defaultSize : SPA_RECTANGLE(8192, 8192);
    // GNOME drops a picture that comes sooner than one interval after the last one, so the limit is
    // twice the rate and process() keeps the pictures that are due (streamRate()).
    const StreamRate pace = streamRate(fps, sized);
    const spa_fraction rate = SPA_FRACTION(static_cast<std::uint32_t>(pace.preferred), 1);
    const spa_fraction minRate = SPA_FRACTION(static_cast<std::uint32_t>(pace.min), 1);
    const spa_fraction maxRate = SPA_FRACTION(static_cast<std::uint32_t>(pace.max), 1);
    const spa_fraction variable = SPA_FRACTION(0, 1);
    spa_pod_frame object;
    spa_pod_builder_push_object(builder, &object, SPA_TYPE_OBJECT_Format, SPA_PARAM_EnumFormat);
    spa_pod_builder_add(builder,
        SPA_FORMAT_mediaType, SPA_POD_Id(SPA_MEDIA_TYPE_video),
        SPA_FORMAT_mediaSubtype, SPA_POD_Id(SPA_MEDIA_SUBTYPE_raw), 0);
    if (modifiers != nullptr && !modifiers->empty()) {
        spa_pod_builder_add(builder, SPA_FORMAT_VIDEO_format, SPA_POD_Id(spaFormat), 0);
        // The modifiers EGL takes; GNOME picks the one it can draw into.
        spa_pod_frame choice;
        spa_pod_builder_prop(builder, SPA_FORMAT_VIDEO_modifier, SPA_POD_PROP_FLAG_MANDATORY | SPA_POD_PROP_FLAG_DONT_FIXATE);
        spa_pod_builder_push_choice(builder, &choice, SPA_CHOICE_Enum, 0);
        spa_pod_builder_long(builder, static_cast<std::int64_t>(modifiers->front()));
        for (const std::uint64_t value : *modifiers) {
            spa_pod_builder_long(builder, static_cast<std::int64_t>(value));
        }
        spa_pod_builder_pop(builder, &choice);
    } else {
        spa_pod_builder_add(builder, SPA_FORMAT_VIDEO_format, SPA_POD_CHOICE_ENUM_Id(5, SPA_VIDEO_FORMAT_BGRx, SPA_VIDEO_FORMAT_BGRx, SPA_VIDEO_FORMAT_RGBx, SPA_VIDEO_FORMAT_BGRA, SPA_VIDEO_FORMAT_RGBA), 0);
    }
    spa_pod_builder_add(builder,
        SPA_FORMAT_VIDEO_size, SPA_POD_CHOICE_RANGE_Rectangle(&defaultSize, &minSize, &maxSize),
        SPA_FORMAT_VIDEO_framerate, SPA_POD_Fraction(&variable),
        SPA_FORMAT_VIDEO_maxFramerate, SPA_POD_CHOICE_RANGE_Fraction(&rate, &minRate, &maxRate), 0);
    return static_cast<const spa_pod*>(spa_pod_builder_pop(builder, &object));
}

void ScreenStream::setRate(int fps) {
    if (loop_ == nullptr || stream_ == nullptr) {
        return;
    }
    pw_thread_loop_lock(loop_);
    // The pace changes at once; GNOME is asked for the new limit on the same stream, so the picture
    // keeps coming. Opening the stream again left it without pictures.
    intervalNs_ = 1'000'000'000LL / std::max(1, fps);
    rate_ = fps;
    dueNs_ = 0;
    lastPictureNs_ = monotonicNs();
    std::uint8_t buffer[8192];
    const spa_pod* params[8];
    const int count = formats(buffer, sizeof buffer, fps, params, 8);
    pw_stream_update_params(stream_, params, static_cast<std::uint32_t>(count));
    pw_thread_loop_unlock(loop_);
}

void ScreenStream::close() {
    if (loop_ == nullptr) {
        return;
    }
    pw_thread_loop_stop(loop_);
    if (timer_ != nullptr) {
        pw_loop_destroy_source(pw_thread_loop_get_loop(loop_), timer_);
        timer_ = nullptr;
    }
    if (kick_ != nullptr) {
        pw_loop_destroy_source(pw_thread_loop_get_loop(loop_), kick_);
        kick_ = nullptr;
    }
    // The stream frees the buffer that was waiting.
    held_ = nullptr;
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
    // The PipeWire thread is gone, so EGL can be let go here.
    gpu_.reset();
    dmabuf_ = false;
}

}
