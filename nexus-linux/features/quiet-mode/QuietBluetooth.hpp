#pragma once

#include "QuietRules.hpp"

#include <array>
#include <vector>

namespace nexus {

inline constexpr char kQuietContext[] = "NEXUS-BLE-DESKTOP-QUIET-1";
inline constexpr char kQuietFromIos[] = "NEXUS-BLE-IOS-TO-DESKTOP-QUIET-1";
using QuietKey = std::array<std::uint8_t, 32>;
using QuietNonce = std::array<std::uint8_t, 12>;

bool isQuietPacket(const std::vector<std::uint8_t>& packet);
std::optional<QuietState> openQuiet(const std::vector<std::uint8_t>& packet, std::uint64_t now, const QuietKey& key);

// NXQ1 uses the same fixed-size GATT write as Find, with its own authenticated header.
std::vector<std::uint8_t> sealQuiet(const std::array<std::uint8_t, 16>& presence, QuietState state,
                                    std::uint64_t sent, const QuietKey& key, const QuietNonce& nonce);

}
