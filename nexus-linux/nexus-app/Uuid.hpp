#pragma once

#include <array>
#include <cstdint>
#include <string>

namespace nexus {

std::string formatUuid(const std::uint8_t bytes[16]);
bool parseUuid(const std::string& text, std::uint8_t out[16]);

}
