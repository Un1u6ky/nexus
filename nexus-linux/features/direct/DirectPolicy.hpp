#pragma once

#include <array>
#include <cstdint>
#include <string>

namespace nexus::direct {

using Address = std::array<std::uint8_t, 4>;
bool canHost(const std::string& platform, int trust, bool nearby, bool lan);
bool accepts(const std::string& platform, std::uint8_t probe, int trust, bool lan);
bool sharesSubnet(const Address& local, const Address& mask, const Address& owner);

}
