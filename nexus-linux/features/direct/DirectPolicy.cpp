#include "DirectPolicy.hpp"

namespace nexus::direct {

bool canHost(const std::string& platform, int trust, bool nearby, bool lan) {
    return trust == 1 && nearby && !lan && (platform == "ios" || platform == "macos" || platform == "linux" || platform == "windows" || platform == "android");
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
