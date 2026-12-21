#include "DirectPolicy.hpp"

int main() {
    using namespace nexus::direct;
    if (!canHost("macos", 1, true, false) || !canHost("ios", 1, true, false) ||
        !canHost("linux", 1, true, false) || canHost("linux", 1, true, true) ||
        canHost("ios", 0, true, false) || !canHost("windows", 1, true, false)) return 1;
    if (!accepts("windows", 0x11, 1, false) || !accepts("android", 0x13, 1, false) ||
        !accepts("linux", 0x15, 1, false) || accepts("windows", 0x10, 1, false) ||
        accepts("linux", 0x13, 1, false) || accepts("android", 0x13, 2, false) ||
        accepts("windows", 0x11, 1, true)) return 2;
    const Address mask{255,255,255,0}, owner{192,168,137,1};
    if (!sharesSubnet({192,168,137,2}, mask, owner) || sharesSubnet(owner, mask, owner) ||
        sharesSubnet({192,168,1,2}, mask, owner) || sharesSubnet({10,0,0,2}, {}, owner)) return 3;
}
