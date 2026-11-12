#pragma once

#include <cstddef>
#include <cstdint>
#include <deque>
#include <mutex>

namespace nexus {

// The sound a phone sends, between the network and the speakers: Int16 samples, channels interleaved.
// Playing starts once a reserve of 80 ms is there, so uneven arrival does not click. When the phone
// runs ahead by more than 400 ms the oldest sound is dropped, so it never falls far behind.
class SoundBuffer {
public:
    SoundBuffer(int sampleRate, int channels);

    void push(const std::int16_t* samples, std::size_t count);
    // Fills out with sound, then silence. The answer is how many samples were real sound.
    std::size_t pop(std::int16_t* out, std::size_t count);
    void reset();
    std::size_t size() const;
    std::size_t reserve() const { return reserve_; }
    std::size_t limit() const { return limit_; }

private:
    mutable std::mutex lock_;
    std::deque<std::int16_t> samples_;
    std::size_t reserve_;
    std::size_t limit_;
    bool started_ = false;
};

// Sixteen-bit samples to the 0…1 level a meter draws.
double soundLevel(const std::int16_t* samples, std::size_t count);

}
