#include "SoundBuffer.hpp"

#include <algorithm>
#include <cmath>

namespace nexus {

SoundBuffer::SoundBuffer(int sampleRate, int channels)
    : reserve_(static_cast<std::size_t>(sampleRate) * static_cast<std::size_t>(channels) * 80 / 1000),
      limit_(static_cast<std::size_t>(sampleRate) * static_cast<std::size_t>(channels) * 400 / 1000) {}

void SoundBuffer::push(const std::int16_t* samples, std::size_t count) {
    std::lock_guard<std::mutex> guard(lock_);
    samples_.insert(samples_.end(), samples, samples + count);
    if (samples_.size() > limit_) {
        // Too far behind: keep the newest reserve and go on from there.
        samples_.erase(samples_.begin(), samples_.end() - static_cast<std::ptrdiff_t>(reserve_));
    }
}

std::size_t SoundBuffer::pop(std::int16_t* out, std::size_t count) {
    std::lock_guard<std::mutex> guard(lock_);
    if (!started_ && samples_.size() >= reserve_) {
        started_ = true;
    }
    std::size_t real = 0;
    if (started_) {
        real = std::min(count, samples_.size());
        std::copy(samples_.begin(), samples_.begin() + static_cast<std::ptrdiff_t>(real), out);
        samples_.erase(samples_.begin(), samples_.begin() + static_cast<std::ptrdiff_t>(real));
        if (samples_.empty() && real < count) {
            // Ran dry: wait for the reserve again instead of playing crumbs.
            started_ = false;
        }
    }
    std::fill(out + real, out + count, static_cast<std::int16_t>(0));
    return real;
}

void SoundBuffer::reset() {
    std::lock_guard<std::mutex> guard(lock_);
    samples_.clear();
    started_ = false;
}

std::size_t SoundBuffer::size() const {
    std::lock_guard<std::mutex> guard(lock_);
    return samples_.size();
}

double soundLevel(const std::int16_t* samples, std::size_t count) {
    if (count == 0) {
        return 0;
    }
    double sum = 0;
    for (std::size_t index = 0; index < count; ++index) {
        const double value = samples[index] / 32768.0;
        sum += value * value;
    }
    return std::clamp(std::sqrt(std::sqrt(sum / static_cast<double>(count))), 0.0, 1.0);
}

}
