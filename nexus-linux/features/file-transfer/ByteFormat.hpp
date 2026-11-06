#pragma once

#include <cstdint>
#include <string>

namespace nexus {

/// The same size text as the other Nexus apps: decimal units (1 MB = 1 000 000 bytes) and a dot,
/// whatever the system language.
std::string formatBytes(std::uint64_t bytes);

}
