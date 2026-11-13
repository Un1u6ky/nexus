#pragma once

#include "Packet.hpp"

#include <array>
#include <optional>

namespace nexus {

using DesktopKey = std::array<std::uint8_t, 32>;

// AES-256-GCM with a random 12-byte nonce: nonce ‖ cipher ‖ tag, as on Mac and Windows.
Bytes sealBytes(const DesktopKey& key, const Bytes& extra, const Bytes& plain);
std::optional<Bytes> openBytes(const DesktopKey& key, const Bytes& extra, const Bytes& sealed);

// Every NXRD packet but Hello, Accept, Reject, Probe, and Present is sealed, with the 28-byte header as extra data.
DesktopPacket protect(DesktopPacket packet, const std::optional<DesktopKey>& key);
std::optional<DesktopPacket> reveal(DesktopPacket packet, const std::optional<DesktopKey>& key);
bool clearKind(DesktopKind kind);

}
