#include "PipeWireSound.hpp"

#include <pipewire/pipewire.h>
#include <spa/param/audio/format-utils.h>

#include <chrono>

namespace nexus {
namespace {

pw_stream_events eventsWith(void (*process)(void*)) {
    pw_stream_events events{};
    events.version = PW_VERSION_STREAM_EVENTS;
    events.process = process;
    return events;
}

const spa_pod* format(spa_pod_builder* builder, int rate, int channels) {
    spa_audio_info_raw info{};
    info.format = SPA_AUDIO_FORMAT_S16_LE;
    info.rate = static_cast<std::uint32_t>(rate);
    info.channels = static_cast<std::uint32_t>(channels);
    if (channels == 1) {
        info.position[0] = SPA_AUDIO_CHANNEL_MONO;
    } else {
        info.position[0] = SPA_AUDIO_CHANNEL_FL;
        info.position[1] = SPA_AUDIO_CHANNEL_FR;
    }
    return spa_format_audio_raw_build(builder, SPA_PARAM_EnumFormat, &info);
}

void destroy(pw_thread_loop*& loop, pw_stream*& stream) {
    if (loop == nullptr) {
        return;
    }
    pw_thread_loop_stop(loop);
    if (stream != nullptr) {
        pw_stream_destroy(stream);
        stream = nullptr;
    }
    pw_thread_loop_destroy(loop);
    loop = nullptr;
}

}

SoundCapture::SoundCapture() {
    pw_init(nullptr, nullptr);
}

SoundCapture::~SoundCapture() {
    stop();
}

bool SoundCapture::start() {
    stop();
    loop_ = pw_thread_loop_new("nexus-sound-capture", nullptr);
    if (loop_ == nullptr) {
        return false;
    }
    static const pw_stream_events events = eventsWith(&SoundCapture::process);
    pw_thread_loop_lock(loop_);
    // The monitor of the default sink: everything this computer plays.
    pw_properties* props = pw_properties_new(
        PW_KEY_MEDIA_TYPE, "Audio",
        PW_KEY_MEDIA_CATEGORY, "Capture",
        PW_KEY_MEDIA_ROLE, "Music",
        PW_KEY_STREAM_CAPTURE_SINK, "true",
        PW_KEY_NODE_NAME, "nexus-sound-capture",
        PW_KEY_NODE_DESCRIPTION, "Nexus sound to phone",
        nullptr);
    pw_properties_setf(props, PW_KEY_NODE_LATENCY, "%d/%d", 480, kRate);
    stream_ = pw_stream_new_simple(pw_thread_loop_get_loop(loop_), "Nexus sound to phone", props, &events, this);
    if (stream_ == nullptr) {
        pw_thread_loop_unlock(loop_);
        destroy(loop_, stream_);
        return false;
    }
    std::uint8_t buffer[1024];
    spa_pod_builder builder = SPA_POD_BUILDER_INIT(buffer, sizeof buffer);
    const spa_pod* params[1] = {format(&builder, kRate, kChannels)};
    const int result = pw_stream_connect(stream_, PW_DIRECTION_INPUT, PW_ID_ANY,
        static_cast<pw_stream_flags>(PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS | PW_STREAM_FLAG_RT_PROCESS), params, 1);
    pw_thread_loop_unlock(loop_);
    if (result < 0 || pw_thread_loop_start(loop_) != 0) {
        destroy(loop_, stream_);
        return false;
    }
    return true;
}

void SoundCapture::stop() {
    destroy(loop_, stream_);
}

void SoundCapture::process(void* user) {
    auto* self = static_cast<SoundCapture*>(user);
    pw_buffer* buffer = pw_stream_dequeue_buffer(self->stream_);
    if (buffer == nullptr) {
        return;
    }
    const spa_data& data = buffer->buffer->datas[0];
    if (data.data != nullptr && data.chunk != nullptr && data.chunk->size > 0 && self->onSamples) {
        const auto now = std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
        self->onSamples(static_cast<std::uint64_t>(now), static_cast<const std::uint8_t*>(data.data) + data.chunk->offset, data.chunk->size);
    }
    pw_stream_queue_buffer(self->stream_, buffer);
}

SoundPlayer::SoundPlayer() {
    pw_init(nullptr, nullptr);
}

SoundPlayer::~SoundPlayer() {
    close();
}

bool SoundPlayer::open(int sampleRate, int channels) {
    close();
    channels_ = channels == 1 ? 1 : 2;
    buffer_ = std::make_unique<SoundBuffer>(sampleRate, channels_);
    loop_ = pw_thread_loop_new("nexus-phone-sound", nullptr);
    if (loop_ == nullptr) {
        return false;
    }
    static const pw_stream_events events = eventsWith(&SoundPlayer::process);
    pw_thread_loop_lock(loop_);
    pw_properties* props = pw_properties_new(
        PW_KEY_MEDIA_TYPE, "Audio",
        PW_KEY_MEDIA_CATEGORY, "Playback",
        PW_KEY_MEDIA_ROLE, "Music",
        PW_KEY_NODE_NAME, "nexus-phone-sound",
        PW_KEY_NODE_DESCRIPTION, "Nexus phone sound",
        nullptr);
    pw_properties_setf(props, PW_KEY_NODE_LATENCY, "%d/%d", sampleRate / 100, sampleRate);
    stream_ = pw_stream_new_simple(pw_thread_loop_get_loop(loop_), "Nexus phone sound", props, &events, this);
    if (stream_ == nullptr) {
        pw_thread_loop_unlock(loop_);
        destroy(loop_, stream_);
        return false;
    }
    std::uint8_t buffer[1024];
    spa_pod_builder builder = SPA_POD_BUILDER_INIT(buffer, sizeof buffer);
    const spa_pod* params[1] = {format(&builder, sampleRate, channels_)};
    const int result = pw_stream_connect(stream_, PW_DIRECTION_OUTPUT, PW_ID_ANY,
        static_cast<pw_stream_flags>(PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS | PW_STREAM_FLAG_RT_PROCESS), params, 1);
    pw_thread_loop_unlock(loop_);
    if (result < 0 || pw_thread_loop_start(loop_) != 0) {
        destroy(loop_, stream_);
        return false;
    }
    return true;
}

void SoundPlayer::push(const std::uint8_t* bytes, std::size_t length) {
    if (buffer_ && length >= 2) {
        const auto* samples = reinterpret_cast<const std::int16_t*>(bytes);
        buffer_->push(samples, length / 2);
        level_ = soundLevel(samples, length / 2);
    }
}

void SoundPlayer::close() {
    destroy(loop_, stream_);
    level_ = 0;
}

void SoundPlayer::process(void* user) {
    auto* self = static_cast<SoundPlayer*>(user);
    pw_buffer* buffer = pw_stream_dequeue_buffer(self->stream_);
    if (buffer == nullptr) {
        return;
    }
    spa_data& data = buffer->buffer->datas[0];
    auto* out = static_cast<std::int16_t*>(data.data);
    if (out != nullptr && self->buffer_) {
        const std::size_t stride = sizeof(std::int16_t) * static_cast<std::size_t>(self->channels_);
        std::size_t frames = data.maxsize / stride;
        if (buffer->requested > 0 && buffer->requested < frames) {
            frames = buffer->requested;
        }
        self->buffer_->pop(out, frames * static_cast<std::size_t>(self->channels_));
        data.chunk->offset = 0;
        data.chunk->stride = static_cast<std::int32_t>(stride);
        data.chunk->size = static_cast<std::uint32_t>(frames * stride);
    }
    pw_stream_queue_buffer(self->stream_, buffer);
}

}
