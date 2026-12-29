#include "DirectPolicy.hpp"

namespace nexus::direct {

bool canUseAdapter(unsigned state, unsigned mode, unsigned capabilities, bool hosting) {
    // NetworkManager: disconnected or an active infrastructure station.
    // Never take over another access point, mesh, or in-progress activation.
    constexpr unsigned ap = 0x40;
    return (!hosting || (capabilities & ap)) && (state == 30 || (state == 100 && mode == 2));
}

void AdapterOptions::include(unsigned state, unsigned mode, unsigned capabilities) {
    if (!canUseAdapter(state, mode, capabilities, false)) return;
    canJoin = true;
    if (state == 30) freeClient = true;
    if (!canUseAdapter(state, mode, capabilities, true)) return;
    canHost = true;
    if (state == 30) freeHost = true;
}

bool canHost(const std::string& platform, int trust, bool nearby, bool lan) {
    return trust == 1 && nearby && !lan && (platform == "ios" || platform == "macos" || platform == "linux" || platform == "windows" || platform == "android");
}

bool canRouteDirect(const std::string& platform, int trust, bool online, bool bluetooth, bool lan,
                    bool direct, bool hasRoute) {
    return online && !direct && !hasRoute && canHost(platform, trust, bluetooth, lan);
}

bool canMediaDirect(const std::string& platform, int trust, bool online, bool bluetooth, bool lan,
                    bool direct, bool hasRoute, bool hasCapability) {
    return hasCapability && canRouteDirect(platform, trust, online, bluetooth, lan, direct, hasRoute);
}

bool accepts(const std::string& platform, std::uint8_t probe, int trust, bool lan) {
    return trust == 1 && !lan && ((platform == "windows" && probe == 0x11) ||
        (platform == "android" && (probe == 0x13 || probe == 0x14)) || (platform == "linux" && probe == 0x15));
}

bool sharesSubnet(const Address& local, const Address& mask, const Address& owner) {
    if (local == owner || mask == Address{} || local[0] == 169) return false;
    for (int i = 0; i < 4; ++i) {
        if ((local[i] & mask[i]) != (owner[i] & mask[i])) return false;
    }
    return true;
}

}
