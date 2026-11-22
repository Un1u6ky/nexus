// NXRD packets as anyone on the LAN can send them to UDP 47623. Built with libFuzzer (NEXUS_FUZZ=ON, clang) or with
// the random driver in nexus-linux/fuzz/FuzzDriver.cpp, which CTest runs. The input is a list of datagrams; each
// one is either raw bytes or a valid packet with the input laid over it, so the fuzzer gets past the header.
#include "Packet.hpp"
#include "Seal.hpp"

#include <cstddef>
#include <cstdint>
#include <cstdlib>

namespace {

nexus::Bytes valid(std::uint8_t which, const nexus::DesktopKey& key) {
    using namespace nexus;
    static const std::vector<DesktopPacket> video = [] {
        Bytes frame(3000);
        for (std::size_t index = 0; index < frame.size(); ++index) frame[index] = static_cast<std::uint8_t>(index * 31);
        return DesktopPacket::protectedVideo(3, 1, 1, 64, 64, true, frame);
    }();
    DesktopPacket packet;
    switch (which % 5) {
    case 0:
        return video[which % video.size()].encode();
    case 1:
        packet.kind = DesktopKind::Hello;
        packet.payload = helloPayload("0f8fad5b-d9cb-469f-a165-70867728950e", Bytes(16, 7));
        return packet.encode();
    case 2:
        packet.kind = DesktopKind::Present;
        packet.payload = probeReply("0f8fad5b-d9cb-469f-a165-70867728950e", "display");
        return packet.encode();
    case 3:
        packet.kind = DesktopKind::Keepalive;
        packet.session = 3;
        return protect(packet, key).encode();
    default:
        packet.kind = DesktopKind::MouseMove;
        packet.session = 3;
        packet.payload = Bytes(12, 1);
        return protect(packet, key).encode();
    }
}

}

extern "C" int LLVMFuzzerTestOneInput(const std::uint8_t* data, std::size_t size) {
    using namespace nexus;
    DesktopKey key{};
    key.fill(5);
    FrameAssembler assembler;
    std::size_t at = 0;
    while (at + 3 <= size) {
        const std::uint8_t mode = data[at];
        const std::size_t length = std::min<std::size_t>(((data[at + 1] << 8) | data[at + 2]) % 1400, size - at - 3);
        const std::uint8_t* body = data + at + 3;
        at += 3 + length;
        Bytes datagram(body, body + length);
        if ((mode & 1) != 0) {
            // A valid packet with the input written over it from some offset, then cut or kept.
            Bytes base = valid(mode >> 1, key);
            const std::size_t from = length == 0 ? 0 : body[0] % (base.size() + 1);
            for (std::size_t index = 1; index < length && from + index - 1 < base.size(); ++index) base[from + index - 1] ^= body[index];
            if ((mode & 2) != 0 && length > 0) base.resize(body[length - 1] % (base.size() + 1));
            datagram = base;
        }
        const Bytes extra(datagram.begin(), datagram.begin() + std::min<std::size_t>(28, datagram.size()));
        (void)openBytes(key, extra, datagram);
        (void)readHello(datagram);
        (void)probeAnswer(datagram);
        (void)hevcHasKeyframe(datagram);
        const auto packet = DesktopPacket::decode(datagram.data(), datagram.size());
        if (!packet) continue;
        (void)reveal(*packet, key);
        (void)readHello(packet->payload);
        (void)probeAnswer(packet->payload);
        if (const auto frame = assembler.ingest(*packet)) {
            if (frame->payload.size() > static_cast<std::size_t>(packet->fragmentCount) * DesktopPacket::kMaxDatagram) std::abort();
        }
    }
    return 0;
}
