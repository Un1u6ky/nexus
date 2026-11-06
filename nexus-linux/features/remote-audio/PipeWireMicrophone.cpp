#include "PipeWireMicrophone.hpp"

#include <pipewire/pipewire.h>
#include <spa/param/audio/format-utils.h>

#include <cstring>

namespace nexus {
namespace {

constexpr int kRate = 48000;

const pw_stream_events kEvents = [] {
    pw_stream_events events{};
    events.version = PW_VERSION_STREAM_EVENTS;
    return events;
}();

pw_stream_events eventsWith(void (*process)(void*)) {
    pw_stream_events events = kEvents;
    events.process = process;
    return events;
}

}

PipeWireMicrophone::PipeWireMicrophone() {
    pw_init(nullptr, nullptr);
}

PipeWireMicrophone::~PipeWireMicrophone() {
    if (loop_ != nullptr) {
        pw_thread_loop_stop(loop_);
        if (stream_ != nullptr) {
            pw_stream_destroy(stream_);
        }
        pw_thread_loop_destroy(loop_);
    }
}

bool PipeWireMicrophone::open() {
    if (stream_ != nullptr) {
        return true;
    }
    loop_ = pw_thread_loop_new("nexus-microphone", nullptr);
    if (loop_ == nullptr) {
        return false;
    }
    static const pw_stream_events events = eventsWith(&PipeWireMicrophone::process);
    pw_thread_loop_lock(loop_);
    pw_properties* props = pw_properties_new(
        PW_KEY_MEDIA_TYPE, "Audio",
        PW_KEY_MEDIA_CATEGORY, "Playback",
        PW_KEY_MEDIA_CLASS, "Audio/Source",
        PW_KEY_NODE_NAME, "nexus-microphone",
        PW_KEY_NODE_DESCRIPTION, "Nexus Microphone",
        PW_KEY_NODE_VIRTUAL, "true",
        PW_KEY_MEDIA_ROLE, "Communication",
        nullptr);
    pw_properties_setf(props, PW_KEY_NODE_LATENCY, "%d/%d", 960, kRate);
    stream_ = pw_stream_new_simple(pw_thread_loop_get_loop(loop_), "Nexus Microphone", props, &events, this);
    if (stream_ == nullptr) {
        pw_thread_loop_unlock(loop_);
        return false;
    }
    std::uint8_t buffer[1024];
    spa_pod_builder builder = SPA_POD_BUILDER_INIT(buffer, sizeof buffer);
    spa_audio_info_raw info{};
    info.format = SPA_AUDIO_FORMAT_S16;
    info.rate = kRate;
    info.channels = 1;
    info.position[0] = SPA_AUDIO_CHANNEL_MONO;
    const spa_pod* params[1] = {spa_format_audio_raw_build(&builder, SPA_PARAM_EnumFormat, &info)};
    const int result = pw_stream_connect(stream_, PW_DIRECTION_OUTPUT, PW_ID_ANY,
        static_cast<pw_stream_flags>(PW_STREAM_FLAG_MAP_BUFFERS | PW_STREAM_FLAG_RT_PROCESS), params, 1);
    pw_thread_loop_unlock(loop_);
    if (result < 0) {
        return false;
    }
    return pw_thread_loop_start(loop_) == 0;
}

void PipeWireMicrophone::process(void* user) {
    auto* self = static_cast<PipeWireMicrophone*>(user);
    pw_buffer* buffer = pw_stream_dequeue_buffer(self->stream_);
    if (buffer == nullptr) {
        return;
    }
    spa_buffer* data = buffer->buffer;
    auto* out = static_cast<std::int16_t*>(data->datas[0].data);
    if (out == nullptr) {
        pw_stream_queue_buffer(self->stream_, buffer);
        return;
    }
    std::size_t frames = data->datas[0].maxsize / sizeof(std::int16_t);
    if (buffer->requested > 0 && buffer->requested < frames) {
        frames = buffer->requested;
    }
    self->ring_.pop(out, frames);
    data->datas[0].chunk->offset = 0;
    data->datas[0].chunk->stride = sizeof(std::int16_t);
    data->datas[0].chunk->size = static_cast<std::uint32_t>(frames * sizeof(std::int16_t));
    pw_stream_queue_buffer(self->stream_, buffer);
}

void PipeWireMicrophone::push(const std::int16_t* samples, std::size_t count) {
    ring_.push(samples, count);
}

void PipeWireMicrophone::reset() {
    ring_.reset();
}

}
