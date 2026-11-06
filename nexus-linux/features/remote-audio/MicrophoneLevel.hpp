#pragma once

#include <cstdint>
#include <deque>
#include <mutex>
#include <vector>

namespace nexus {

// min(1, RMS × 4) of 16-bit samples, as on Mac and Windows.
double microphoneLevel(const std::int16_t* samples, std::size_t count);

// Phone PCM waiting for the Nexus Microphone. Keeps at most 0.5 s; after running dry it
// waits for 60 ms of sound before playing again, so short gaps do not crackle.
class PcmRing {
public:
    static constexpr std::size_t kLimit = 24000;
    static constexpr std::size_t kStart = 2880;

    void push(const std::int16_t* samples, std::size_t count);
    // Fills out with sound or silence. Returns the samples that were real sound.
    std::size_t pop(std::int16_t* out, std::size_t count);
    void reset();
    std::size_t size() const;

private:
    mutable std::mutex lock_;
    std::deque<std::int16_t> samples_;
    bool started_ = false;
};

}
