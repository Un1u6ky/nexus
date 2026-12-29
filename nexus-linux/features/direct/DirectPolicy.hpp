#pragma once

#include <algorithm>
#include <array>
#include <cstdint>
#include <string>

namespace nexus::direct {

// ATT opcode and handle plus the Direct frame marker occupy four bytes.
constexpr int pairPayload(int mtu) { return std::clamp(mtu - 4, 19, 128); }

using Address = std::array<std::uint8_t, 4>;
bool canHost(const std::string& platform, int trust, bool nearby, bool lan);

/// A feature can ask for a direct session only when the device is trusted,
/// nearby and has no network route yet.
bool canRouteDirect(const std::string& platform, int trust, bool online, bool bluetooth, bool lan,
                    bool direct, bool hasRoute);

/// A camera or microphone start can ask for a direct session only when the
/// device is trusted, nearby and has no network route yet.
bool canMediaDirect(const std::string& platform, int trust, bool online, bool bluetooth, bool lan,
                    bool direct, bool hasRoute, bool hasCapability);
bool accepts(const std::string& platform, std::uint8_t probe, int trust, bool lan);
bool sharesSubnet(const Address& local, const Address& mask, const Address& owner);
bool canUseAdapter(unsigned state, unsigned mode, unsigned capabilities, bool hosting);

struct AdapterOptions {
    bool canJoin = false, canHost = false, freeHost = false, freeClient = false;
    void include(unsigned state, unsigned mode, unsigned capabilities);
    bool preferJoin() const { return freeClient && !freeHost; }
};

}
