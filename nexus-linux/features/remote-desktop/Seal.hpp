#pragma once

#include "Packet.hpp"

#include <array>
#include <optional>

namespace nexus {

using DesktopKey = std::array<std::uint8_t, 32>;

// AES-256-GCM with a random 12-byte nonce: nonce ‖ cipher ‖ tag, as on Mac and Windows.
Bytes sealBytes(const DesktopKey& key, const Bytes& extra, const Bytes& plain);
std::optional<Bytes> openBytes(const DesktopKey& key, const Bytes& extra, const Bytes& sealed);

// Every NXRD packet but Hello, Challenge, Reject, Probe, and Present is sealed, with the 28-byte header as extra data.
DesktopPacket protect(DesktopPacket packet, const std::optional<DesktopKey>& key);
std::optional<DesktopPacket> reveal(DesktopPacket packet, const std::optional<DesktopKey>& key);
bool clearKind(DesktopKind kind);

// The key of one screen session is the core's HKDF of the pair key (nexus_udp_key) with this context:
// "NXRD", the viewer's nonce, and the host's.
Bytes handshakeContext(const Bytes& viewerNonce, const Bytes& hostNonce);
Bytes handshakeNonce();
// A hello: the viewer's rotating id as 36 characters, then its nonce. Never the device id or key.
Bytes helloPayload(const std::string& rotatingId, const Bytes& nonce);
// The rotating id in lower case and the nonce, or nothing for a hello of another shape.
std::optional<std::pair<std::string, Bytes>> readHello(const Bytes& payload);

}
