#include "DirectPolicy.hpp"

int main() {
    using namespace nexus::direct;
    static_assert(pairPayload(0) == 19 && pairPayload(23) == 19);
    static_assert(pairPayload(100) == 96 && pairPayload(517) == 128);
    AdapterOptions options;
    options.include(100, 3, 0x40);
    if (options.canJoin || options.canHost) return 5;
    options.include(100, 2, 0x40);
    if (!options.canJoin || !options.canHost || options.preferJoin()) return 6;
    options.include(30, 0, 0);
    if (!options.preferJoin()) return 7;
    options.include(30, 0, 0x40);
    if (options.preferJoin() || !options.freeHost) return 8;
    if (!canUseAdapter(30, 0, 0x40, true) || !canUseAdapter(100, 2, 0x40, true) ||
        !canUseAdapter(100, 2, 0, false) || canUseAdapter(30, 0, 0, true) ||
        canUseAdapter(100, 3, 0x40, true) || canUseAdapter(70, 2, 0x40, false)) return 4;
    if (!canHost("macos", 1, true, false) || !canHost("ios", 1, true, false) ||
        !canHost("linux", 1, true, false) || canHost("linux", 1, true, true) ||
        canHost("ios", 0, true, false) || !canHost("windows", 1, true, false)) return 1;
    if (!canRouteDirect("windows", 1, true, true, false, false, false) ||
        canRouteDirect("windows", 1, false, true, false, false, false) ||
        canRouteDirect("windows", 1, true, true, false, true, false) ||
        canRouteDirect("windows", 1, true, true, true, false, false) ||
        canRouteDirect("windows", 1, true, true, false, false, true) ||
        canRouteDirect("ios", 0, true, true, false, false, false)) return 10;
    if (!canMediaDirect("ios", 1, true, true, false, false, false, true) ||
        !canMediaDirect("android", 1, true, true, false, false, false, true) ||
        canMediaDirect("ios", 1, false, true, false, false, false, true) ||
        canMediaDirect("ios", 0, true, true, false, false, false, true) ||
        canMediaDirect("ios", 1, true, false, false, false, false, true) ||
        canMediaDirect("ios", 1, true, true, true, false, false, true) ||
        canMediaDirect("ios", 1, true, true, false, true, false, true) ||
        canMediaDirect("ios", 1, true, true, false, false, true, true) ||
        canMediaDirect("ios", 1, true, true, false, false, false, false) ||
        canMediaDirect("web", 1, true, true, false, false, false, true)) return 9;
    if (!accepts("windows", 0x11, 1, false) || !accepts("android", 0x13, 1, false) ||
        !accepts("linux", 0x15, 1, false) || accepts("windows", 0x10, 1, false) ||
        accepts("linux", 0x13, 1, false) || accepts("android", 0x13, 2, false) ||
        accepts("windows", 0x11, 1, true)) return 2;
    const Address mask{255,255,255,0}, owner{192,168,137,1};
    if (!sharesSubnet({192,168,137,2}, mask, owner) || sharesSubnet(owner, mask, owner) ||
        sharesSubnet({192,168,1,2}, mask, owner) || sharesSubnet({10,0,0,2}, {}, owner)) return 3;
}
