#include "MicrophoneLevel.hpp"

#include <algorithm>
#include <cmath>

namespace nexus {

double microphoneLevel(const std::int16_t* samples, std::size_t count) {
    if (count == 0) {
        return 0;
    }
    double sum = 0;
    for (std::size_t index = 0; index < count; ++index) {
        const double value = samples[index] / 32768.0;
        sum += value * value;
    }
    return std::min(1.0, std::sqrt(sum / count) * 4);
}

void PcmRing::push(const std::int16_t* samples, std::size_t count) {
    std::lock_guard<std::mutex> guard(lock_);
    samples_.insert(samples_.end(), samples, samples + count);
    while (samples_.size() > kLimit) {
        samples_.pop_front();
    }
}

std::size_t PcmRing::pop(std::int16_t* out, std::size_t count) {
    std::lock_guard<std::mutex> guard(lock_);
    if (!started_ && samples_.size() >= kStart) {
        started_ = true;
    }
    std::size_t real = 0;
    if (started_) {
        real = std::min(count, samples_.size());
        std::copy(samples_.begin(), samples_.begin() + static_cast<long>(real), out);
        samples_.erase(samples_.begin(), samples_.begin() + static_cast<long>(real));
        if (samples_.empty()) {
            started_ = false;
        }
    }
    std::fill(out + real, out + count, 0);
    return real;
}

void PcmRing::reset() {
    std::lock_guard<std::mutex> guard(lock_);
    samples_.clear();
    started_ = false;
}

std::size_t PcmRing::size() const {
    std::lock_guard<std::mutex> guard(lock_);
    return samples_.size();
}

}
