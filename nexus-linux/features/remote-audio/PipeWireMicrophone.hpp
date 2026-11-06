#pragma once

#include "MicrophoneLevel.hpp"

#include <atomic>

struct pw_thread_loop;
struct pw_stream;

namespace nexus {

// "Nexus Microphone": a PipeWire source that every app can record from. It exists while
// Nexus runs and plays the phone's microphone, or silence when there is none.
class PipeWireMicrophone {
public:
    PipeWireMicrophone();
    ~PipeWireMicrophone();

    bool open();
    bool isOpen() const { return stream_ != nullptr; }
    void push(const std::int16_t* samples, std::size_t count);
    void reset();

private:
    static void process(void* user);

    pw_thread_loop* loop_ = nullptr;
    pw_stream* stream_ = nullptr;
    PcmRing ring_;
};

}
