#pragma once

#include "SoundBuffer.hpp"

#include <cstdint>
#include <functional>
#include <memory>

struct pw_stream;
struct pw_thread_loop;

namespace nexus {

// What this computer plays, taken from the monitor of the default speakers: 48 kHz stereo Int16.
class SoundCapture {
public:
    static constexpr int kRate = 48000;
    static constexpr int kChannels = 2;

    SoundCapture();
    ~SoundCapture();

    // Called on the PipeWire thread with each block.
    std::function<void(std::uint64_t timestampUs, const std::uint8_t* bytes, std::size_t length)> onSamples;

    bool start();
    void stop();
    bool running() const { return stream_ != nullptr; }

    static void process(void* user);

private:
    pw_thread_loop* loop_ = nullptr;
    pw_stream* stream_ = nullptr;
};

// Plays the sound a phone sends through this computer's speakers.
class SoundPlayer {
public:
    SoundPlayer();
    ~SoundPlayer();

    bool open(int sampleRate, int channels);
    // Called on the core's media thread.
    void push(const std::uint8_t* bytes, std::size_t length);
    void close();
    bool playing() const { return stream_ != nullptr; }
    double level() const { return level_; }

    static void process(void* user);

private:
    pw_thread_loop* loop_ = nullptr;
    pw_stream* stream_ = nullptr;
    std::unique_ptr<SoundBuffer> buffer_;
    int channels_ = 2;
    double level_ = 0;
};

}
