#include "HeadsetAudio.hpp"

#include <pipewire/pipewire.h>
#include <pipewire/extensions/metadata.h>
#include <spa/param/audio/format-utils.h>
#include <spa/utils/hook.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cstdint>
#include <cstring>
#include <ctime>
#include <mutex>
#include <thread>
#include <vector>

namespace nexus {
namespace {

constexpr int kRate = 16000;
constexpr std::size_t kRingSamples = kRate / 2;

std::string normalizedAddress(std::string value) {
    std::string out;
    for (const char c : value) {
        if (c != ':' && c != '-' && c != ' ') {
            out.push_back(static_cast<char>(std::tolower(static_cast<unsigned char>(c))));
        }
    }
    return out;
}

std::string metadataName(const char* value) {
    if (value == nullptr) return {};
    const std::string text(value);
    const auto key = text.find("\"name\"");
    if (key == std::string::npos) return {};
    auto colon = text.find(':', key + 6);
    if (colon == std::string::npos) return {};
    auto quote = text.find('"', colon + 1);
    if (quote == std::string::npos) return {};
    std::string out;
    for (std::size_t i = quote + 1; i < text.size(); ++i) {
        if (text[i] == '\\' && i + 1 < text.size()) {
            out.push_back(text[++i]);
            continue;
        }
        if (text[i] == '"') break;
        out.push_back(text[i]);
    }
    return out;
}

struct Ring {
    std::mutex mutex;
    std::vector<std::int16_t> samples;
    std::size_t read = 0;
    std::size_t write = 0;
    std::size_t count = 0;

    void push(const std::int16_t* input, std::size_t length) {
        if (input == nullptr || length == 0) return;
        std::lock_guard<std::mutex> lock(mutex);
        if (samples.empty()) samples.resize(kRingSamples);
        for (std::size_t i = 0; i < length; ++i) {
            if (count == samples.size()) {
                read = (read + 1) % samples.size();
                --count;
            }
            samples[write] = input[i];
            write = (write + 1) % samples.size();
            ++count;
        }
    }

    std::size_t pop(std::int16_t* output, std::size_t length) {
        if (output == nullptr || length == 0) return 0;
        std::lock_guard<std::mutex> lock(mutex);
        if (samples.empty()) return 0;
        std::size_t written = 0;
        while (written < length && count > 0) {
            output[written++] = samples[read];
            read = (read + 1) % samples.size();
            --count;
        }
        return written;
    }
};

}

struct HeadsetAudio::Impl {
    enum StreamKind { PhoneCapture, SpeakerPlayback, MicCapture, PhonePlayback };

    struct Slot {
        Impl* impl = nullptr;
        StreamKind kind = PhoneCapture;
        pw_stream* stream = nullptr;
        spa_hook hook{};
    };

    std::atomic<bool> running{false};
    std::atomic<bool> failed{false};
    bool threadStarted = false;
    pw_main_loop* loop = nullptr;
    pw_context* context = nullptr;
    pw_core* core = nullptr;
    pw_registry* registry = nullptr;
    pw_metadata* metadata = nullptr;
    spa_hook registryHook{};
    spa_hook metadataHook{};
    bool registryListened = false;
    bool metadataListened = false;
    spa_source* timer = nullptr;
    std::thread thread;

    std::string address;
    std::string phoneSource;
    std::string phoneSink;
    std::string defaultSink;
    std::string defaultSource;
    bool streamsStarted = false;
    std::vector<std::unique_ptr<Slot>> slots;
    Ring toSpeaker;
    Ring toPhone;

    ~Impl() { stop(); }

    void stop() {
        if (loop != nullptr && threadStarted) {
            pw_main_loop_quit(loop);
        }
        if (thread.joinable()) thread.join();
        threadStarted = false;
        for (auto& slot : slots) {
            if (slot->stream != nullptr) {
                pw_stream_destroy(slot->stream);
                slot->stream = nullptr;
            }
        }
        slots.clear();
        if (metadataListened) {
            spa_hook_remove(&metadataHook);
            metadataListened = false;
        }
        if (registryListened) {
            spa_hook_remove(&registryHook);
            registryListened = false;
        }
        if (timer != nullptr && loop != nullptr) {
            pw_loop_destroy_source(pw_main_loop_get_loop(loop), timer);
            timer = nullptr;
        }
        if (core != nullptr) {
            pw_core_disconnect(core);
            core = nullptr;
        }
        metadata = nullptr;
        registry = nullptr;
        if (context != nullptr) {
            pw_context_destroy(context);
            context = nullptr;
        }
        if (loop != nullptr) {
            pw_main_loop_destroy(loop);
            loop = nullptr;
        }
        running.store(false);
        streamsStarted = false;
    }

    static void onStateChanged(void* data, pw_stream_state, pw_stream_state state, const char*) {
        auto* slot = static_cast<Slot*>(data);
        if (state == PW_STREAM_STATE_ERROR) {
            slot->impl->running.store(false);
            slot->impl->failed.store(true);
        }
    }

    static void onProcess(void* data) {
        auto* slot = static_cast<Slot*>(data);
        Impl* impl = slot->impl;
        pw_buffer* buffer = pw_stream_dequeue_buffer(slot->stream);
        if (buffer == nullptr) return;
        spa_data& data0 = buffer->buffer->datas[0];
        if (slot->kind == PhoneCapture || slot->kind == MicCapture) {
            if (data0.data != nullptr && data0.chunk != nullptr && data0.chunk->size > 0
                && data0.chunk->offset + data0.chunk->size <= data0.maxsize) {
                const auto* samples = reinterpret_cast<const std::int16_t*>(
                    static_cast<const std::uint8_t*>(data0.data) + data0.chunk->offset);
                Ring& ring = slot->kind == PhoneCapture ? impl->toSpeaker : impl->toPhone;
                ring.push(samples, data0.chunk->size / sizeof(std::int16_t));
            }
        } else {
            const std::size_t frames = data0.maxsize / sizeof(std::int16_t);
            const std::size_t wanted = buffer->requested > 0 && buffer->requested < frames
                ? static_cast<std::size_t>(buffer->requested) : frames;
            auto* out = static_cast<std::int16_t*>(data0.data);
            if (out != nullptr) {
                std::memset(out, 0, wanted * sizeof(std::int16_t));
                Ring& ring = slot->kind == SpeakerPlayback ? impl->toSpeaker : impl->toPhone;
                ring.pop(out, wanted);
                data0.chunk->offset = 0;
                data0.chunk->stride = sizeof(std::int16_t);
                data0.chunk->size = static_cast<std::uint32_t>(wanted * sizeof(std::int16_t));
            }
        }
        pw_stream_queue_buffer(slot->stream, buffer);
    }

    static int onMetadataProperty(void* data, std::uint32_t, const char* key, const char*, const char* value) {
        auto* impl = static_cast<Impl*>(data);
        if (key == nullptr || value == nullptr) return 0;
        if (std::strcmp(key, "default.audio.sink") == 0) {
            impl->defaultSink = metadataName(value);
        } else if (std::strcmp(key, "default.audio.source") == 0) {
            impl->defaultSource = metadataName(value);
        } else {
            return 0;
        }
        impl->tryStartStreams();
        return 0;
    }

    static void onGlobal(void* data, std::uint32_t id, std::uint32_t, const char* type, std::uint32_t,
                         const spa_dict* props) {
        auto* impl = static_cast<Impl*>(data);
        if (type == nullptr || props == nullptr) return;
        if (std::strcmp(type, PW_TYPE_INTERFACE_Metadata) == 0) {
            const char* name = spa_dict_lookup(props, PW_KEY_METADATA_NAME);
            if (name != nullptr && std::strcmp(name, "default") == 0 && impl->metadata == nullptr) {
                static const pw_metadata_events events = [] {
                    pw_metadata_events value{};
                    value.version = PW_VERSION_METADATA_EVENTS;
                    value.property = &Impl::onMetadataProperty;
                    return value;
                }();
                impl->metadata = static_cast<pw_metadata*>(
                    pw_registry_bind(impl->registry, id, PW_TYPE_INTERFACE_Metadata, PW_VERSION_METADATA, 0));
                if (impl->metadata != nullptr) {
                    pw_metadata_add_listener(impl->metadata, &impl->metadataHook, &events, impl);
                    impl->metadataListened = true;
                }
            }
            return;
        }
        if (std::strcmp(type, PW_TYPE_INTERFACE_Node) != 0) return;
        const char* mediaClass = spa_dict_lookup(props, PW_KEY_MEDIA_CLASS);
        if (mediaClass == nullptr || (std::strcmp(mediaClass, "Audio/Source") != 0
                                      && std::strcmp(mediaClass, "Audio/Sink") != 0)) {
            return;
        }
        const char* address = spa_dict_lookup(props, "api.bluez5.address");
        if (address == nullptr || normalizedAddress(address) != impl->address) return;
        const char* profile = spa_dict_lookup(props, "api.bluez5.profile");
        // With a phone as Audio Gateway the local Hands-Free profile is exposed as
        // "headset-audio-gateway" (older versions may call it "headset-head-unit").
        if (profile != nullptr && std::strncmp(profile, "headset-", 8) != 0) return;
        const char* nodeName = spa_dict_lookup(props, PW_KEY_NODE_NAME);
        if (nodeName == nullptr || *nodeName == '\0') return;
        if (std::strcmp(mediaClass, "Audio/Source") == 0) {
            impl->phoneSource = nodeName;
        } else {
            impl->phoneSink = nodeName;
        }
        impl->tryStartStreams();
    }

    static void onTimer(void* data, std::uint64_t) {
        auto* impl = static_cast<Impl*>(data);
        if (!impl->running.load() && !impl->failed.exchange(true)) {
            pw_main_loop_quit(impl->loop);
        }
    }

    static void onRegistryEvent(void* data, std::uint32_t id, std::uint32_t permissions, const char* type,
                                std::uint32_t version, const spa_dict* props) {
        onGlobal(data, id, permissions, type, version, props);
    }

    Slot* addStream(StreamKind kind, pw_direction direction, const std::string& nodeName,
                    const std::string& target, const char* streamName) {
        pw_properties* props = pw_properties_new(
            PW_KEY_MEDIA_TYPE, "Audio",
            PW_KEY_MEDIA_CATEGORY, direction == PW_DIRECTION_INPUT ? "Capture" : "Playback",
            PW_KEY_MEDIA_ROLE, "Communication",
            PW_KEY_NODE_NAME, streamName,
            PW_KEY_NODE_DESCRIPTION, "Nexus phone call",
            nullptr);
        if (props == nullptr) return nullptr;
        if (!target.empty()) pw_properties_set(props, PW_KEY_TARGET_OBJECT, target.c_str());
        pw_properties_set(props, PW_KEY_NODE_DONT_RECONNECT, "true");
        pw_properties_setf(props, PW_KEY_NODE_LATENCY, "%d/%d", kRate / 50, kRate);
        auto slot = std::make_unique<Slot>();
        slot->impl = this;
        slot->kind = kind;
        slot->stream = pw_stream_new(core, streamName, props);
        if (slot->stream == nullptr) return nullptr;
        static const pw_stream_events events = [] {
            pw_stream_events value{};
            value.version = PW_VERSION_STREAM_EVENTS;
            value.state_changed = &Impl::onStateChanged;
            value.process = &Impl::onProcess;
            return value;
        }();
        pw_stream_add_listener(slot->stream, &slot->hook, &events, slot.get());
        std::uint8_t buffer[1024];
        spa_pod_builder builder = SPA_POD_BUILDER_INIT(buffer, sizeof(buffer));
        spa_audio_info_raw info{};
        info.format = SPA_AUDIO_FORMAT_S16_LE;
        info.rate = kRate;
        info.channels = 1;
        info.position[0] = SPA_AUDIO_CHANNEL_MONO;
        const spa_pod* params[1] = {spa_format_audio_raw_build(&builder, SPA_PARAM_EnumFormat, &info)};
        const int result = pw_stream_connect(slot->stream, direction, PW_ID_ANY,
            static_cast<pw_stream_flags>(PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS
                | PW_STREAM_FLAG_RT_PROCESS), params, 1);
        if (result < 0) {
            pw_stream_destroy(slot->stream);
            slot->stream = nullptr;
            return nullptr;
        }
        Slot* raw = slot.get();
        slots.push_back(std::move(slot));
        (void)nodeName;
        return raw;
    }

    void tryStartStreams() {
        if (streamsStarted || phoneSource.empty() || phoneSink.empty()
            || defaultSink.empty() || defaultSource.empty()) {
            return;
        }
        streamsStarted = true;
        if (defaultSink == phoneSource || defaultSink == phoneSink
            || defaultSource == phoneSource || defaultSource == phoneSink) {
            failed.store(true);
            return;
        }
        if (addStream(PhoneCapture, PW_DIRECTION_INPUT, phoneSource, phoneSource, "nexus-headset-phone-capture") == nullptr
            || addStream(SpeakerPlayback, PW_DIRECTION_OUTPUT, defaultSink, defaultSink, "nexus-headset-speaker") == nullptr
            || addStream(MicCapture, PW_DIRECTION_INPUT, defaultSource, defaultSource, "nexus-headset-mic-capture") == nullptr
            || addStream(PhonePlayback, PW_DIRECTION_OUTPUT, phoneSink, phoneSink, "nexus-headset-phone-playback") == nullptr) {
            failed.store(true);
            return;
        }
        running.store(true);
        failed.store(false);
    }
};

HeadsetAudio::HeadsetAudio() : impl_(std::make_unique<Impl>()) {
    pw_init(nullptr, nullptr);
}

HeadsetAudio::~HeadsetAudio() = default;

void HeadsetAudio::start(const std::string& address) {
    impl_->stop();
    impl_->address = normalizedAddress(address);
    impl_->failed.store(false);
    impl_->streamsStarted = false;
    impl_->phoneSource.clear();
    impl_->phoneSink.clear();
    impl_->defaultSink.clear();
    impl_->defaultSource.clear();
    impl_->timer = nullptr;
    if (impl_->address.empty()) {
        impl_->failed.store(true);
        return;
    }
    impl_->loop = pw_main_loop_new(nullptr);
    if (impl_->loop == nullptr) {
        impl_->failed.store(true);
        return;
    }
    impl_->context = pw_context_new(pw_main_loop_get_loop(impl_->loop), nullptr, 0);
    impl_->core = impl_->context != nullptr ? pw_context_connect(impl_->context, nullptr, 0) : nullptr;
    impl_->registry = impl_->core != nullptr
        ? pw_core_get_registry(impl_->core, PW_VERSION_REGISTRY, 0) : nullptr;
    if (impl_->registry == nullptr) {
        impl_->failed.store(true);
        impl_->stop();
        return;
    }
    static const pw_registry_events registryEvents = [] {
        pw_registry_events value{};
        value.version = PW_VERSION_REGISTRY_EVENTS;
        value.global = &Impl::onRegistryEvent;
        return value;
    }();
    // The registry listener stays for the life of the loop so nodes and default metadata changes arrive.
    pw_registry_add_listener(impl_->registry, &impl_->registryHook, &registryEvents, impl_.get());
    impl_->registryListened = true;
    impl_->timer = pw_loop_add_timer(pw_main_loop_get_loop(impl_->loop), &Impl::onTimer, impl_.get());
    if (impl_->timer != nullptr) {
        timespec timeout{5, 0};
        pw_loop_update_timer(pw_main_loop_get_loop(impl_->loop), impl_->timer, &timeout, nullptr, false);
    }
    impl_->thread = std::thread([this] { pw_main_loop_run(impl_->loop); });
    impl_->threadStarted = true;
}

void HeadsetAudio::stop() {
    impl_->stop();
}

bool HeadsetAudio::running() const {
    return impl_->running.load();
}

bool HeadsetAudio::failed() const {
    return impl_->failed.load();
}

}
