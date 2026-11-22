// NXSK announcements and NXSE pointer packets as anyone on the LAN can send them to UDP 47621. Built with libFuzzer
// (NEXUS_FUZZ=ON, clang) or with the random driver in nexus-linux/fuzz/FuzzDriver.cpp, which CTest runs.
#include "PointerWire.hpp"

#include <cstddef>
#include <cstdint>
#include <cstdlib>

extern "C" int LLVMFuzzerTestOneInput(const std::uint8_t* data, std::size_t size) {
    using namespace nexus;
    DesktopKey key{};
    key.fill(3);
    PointerReplay replay;
    int taken = 0;
    std::size_t at = 0;
    while (at + 2 <= size) {
        const std::uint8_t mode = data[at];
        const std::size_t length = std::min<std::size_t>(data[at + 1], size - at - 2);
        const std::uint8_t* body = data + at + 2;
        at += 2 + length;
        Bytes datagram(body, body + length);
        if ((mode & 1) != 0) {
            // A valid announcement or sealed packet with the input written over it.
            Bytes base;
            if ((mode & 2) != 0) {
                DeviceId id{};
                id.fill(9);
                base = encodeAnnouncement(id, 2560, 1440, Bytes(kPointerNonce, 4));
            } else {
                base = sealPointer(key, 1 + (mode >> 2), Bytes(40, mode));
            }
            for (std::size_t index = 0; index < length && index < base.size(); ++index) base[(index * 7) % base.size()] ^= body[index];
            if ((mode & 4) != 0 && length > 0) base.resize(body[0] % (base.size() + 1));
            datagram = base;
        }
        (void)readAnnouncement(datagram.data(), datagram.size());
        if (const auto opened = openPointer(key, datagram.data(), datagram.size())) {
            if (opened->packet.size() != 40) std::abort();
            if (replay.fresh("sender", opened->counter)) ++taken;
        }
    }
    // Only the valid sealed packets this input can name, each counter once: at most 64.
    if (taken > 64) std::abort();
    return 0;
}
