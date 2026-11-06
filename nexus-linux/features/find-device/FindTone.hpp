#pragma once

#include <cstdint>
#include <vector>

namespace nexus {

// The same 20 second burst as the Mac, iPhone, and Windows: 48 kHz mono,
// 880 Hz plus 3520 Hz for 0.22 s in every 0.6 s.
std::vector<std::int16_t> findTonePcm();
std::vector<std::uint8_t> findToneWave();

}
