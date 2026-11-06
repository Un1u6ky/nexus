#include "FindTone.hpp"

#include <algorithm>
#include <cmath>

namespace nexus {
namespace {

void put32(std::vector<std::uint8_t>& out, std::size_t at, std::uint32_t value) {
    for (int index = 0; index < 4; ++index) {
        out[at + static_cast<std::size_t>(index)] = static_cast<std::uint8_t>(value >> (8 * index));
    }
}

}

std::vector<std::int16_t> findTonePcm() {
    constexpr int rate = 48000;
    constexpr int seconds = 20;
    std::vector<std::int16_t> pcm(static_cast<std::size_t>(rate * seconds));
    for (std::size_t index = 0; index < pcm.size(); ++index) {
        const double time = static_cast<double>(index) / rate;
        const double cycle = std::fmod(time, 0.6);
        double sample = 0;
        if (cycle < 0.22) {
            sample = std::sin(2 * M_PI * 880 * time) * 0.62 + std::sin(2 * M_PI * 3520 * time) * 0.33;
        }
        const int value = static_cast<int>(static_cast<float>(sample) * 32767);
        pcm[index] = static_cast<std::int16_t>(std::clamp(value, -32768, 32767));
    }
    return pcm;
}

std::vector<std::uint8_t> findToneWave() {
    const auto pcm = findTonePcm();
    const auto data = static_cast<std::uint32_t>(pcm.size() * 2);
    std::vector<std::uint8_t> wav(44 + data);
    const char* riff = "RIFF";
    const char* wave = "WAVEfmt ";
    std::copy(riff, riff + 4, wav.begin());
    put32(wav, 4, 36 + data);
    std::copy(wave, wave + 8, wav.begin() + 8);
    put32(wav, 16, 16);
    wav[20] = 1;
    wav[22] = 1;
    put32(wav, 24, 48000);
    put32(wav, 28, 48000 * 2);
    wav[32] = 2;
    wav[34] = 16;
    const char* chunk = "data";
    std::copy(chunk, chunk + 4, wav.begin() + 36);
    put32(wav, 40, data);
    for (std::size_t index = 0; index < pcm.size(); ++index) {
        const auto value = static_cast<std::uint16_t>(pcm[index]);
        wav[44 + index * 2] = static_cast<std::uint8_t>(value);
        wav[45 + index * 2] = static_cast<std::uint8_t>(value >> 8);
    }
    return wav;
}

}
