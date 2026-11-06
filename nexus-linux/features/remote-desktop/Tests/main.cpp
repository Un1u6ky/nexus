#include "MacKeys.hpp"
#include "Packet.hpp"
#include "Seal.hpp"

#include <cstdlib>
#include <iostream>

namespace {

int checks = 0;

void expect(bool value, const char* what) {
    ++checks;
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

nexus::Bytes pattern(std::size_t size) {
    nexus::Bytes bytes(size);
    for (std::size_t index = 0; index < size; ++index) bytes[index] = static_cast<std::uint8_t>((index * 17) & 0xFF);
    return bytes;
}

std::optional<nexus::AssembledFrame> feed(const std::vector<nexus::DesktopPacket>& packets, const std::vector<int>& drop) {
    nexus::FrameAssembler assembler;
    std::optional<nexus::AssembledFrame> frame;
    for (std::size_t index = 0; index < packets.size(); ++index) {
        bool skip = false;
        for (int lost : drop) skip = skip || static_cast<int>(index) == lost;
        if (skip) continue;
        const auto bytes = packets[index].encode();
        const auto decoded = nexus::DesktopPacket::decode(bytes.data(), bytes.size());
        if (auto done = assembler.ingest(*decoded)) frame = done;
    }
    return frame;
}

}

int main() {
    using nexus::DesktopPacket;
    const auto shard = static_cast<std::size_t>(DesktopPacket::kShardSize);

    const auto payload = pattern(shard * 2 + 40);
    const auto packets = DesktopPacket::protectedVideo(7, 3, 99, 1920, 1080, true, payload);
    expect(packets.size() == 5, "three shards and two parity packets");
    for (const auto& packet : packets) {
        expect(packet.encode().size() + 28 <= 1200, "every sealed packet fits 1200 bytes");
    }
    auto whole = feed(packets, {});
    expect(whole && whole->payload == payload && whole->keyframe && whole->width == 1920, "frame round trip");
    auto one = feed(packets, {1});
    expect(one && one->payload == payload, "one lost shard restored");
    auto last = feed(packets, {2});
    expect(last && last->payload == payload, "the short last shard restored to its length");

    const auto three = pattern(shard * 3 + 10);
    const auto more = DesktopPacket::protectedVideo(7, 4, 0, 10, 10, false, three);
    auto two = feed(more, {0, 2});
    expect(two && two->payload == three, "two lost shards restored");
    auto withoutParity = feed(more, {1, 4});
    expect(withoutParity && withoutParity->payload == three, "restored from the second parity when the first is lost");
    expect(!feed(more, {0, 1, 2}), "three holes cannot be restored");

    nexus::FrameAssembler assembler;
    auto frameA = DesktopPacket::protectedVideo(1, 10, 0, 1, 1, false, pattern(shard * 2));
    auto frameB = DesktopPacket::protectedVideo(1, 11, 0, 1, 1, false, pattern(10));
    assembler.ingest(frameA[0]);
    auto newer = assembler.ingest(frameB[0]);
    expect(assembler.replacedUnfinishedFrame() && newer && newer->id == 11, "a newer frame replaces an unfinished one");
    expect(!assembler.ingest(frameA[1]), "late fragments of an old frame are ignored");

    nexus::DesktopKey key{};
    key[0] = 9;
    DesktopPacket input;
    input.kind = nexus::DesktopKind::Key;
    input.frameId = 5;
    input.payload = {0, 0x31, 1, 0};
    const auto sealed = nexus::protect(input, key);
    expect(sealed.payload.size() == input.payload.size() + 28, "seal overhead 28");
    const auto opened = nexus::reveal(sealed, key);
    expect(opened && opened->payload == input.payload, "seal round trip");
    auto tampered = sealed;
    tampered.frameId = 6;
    expect(!nexus::reveal(tampered, key), "the header is authenticated");
    DesktopPacket hello;
    hello.kind = nexus::DesktopKind::Hello;
    hello.payload = {1, 2, 3};
    expect(nexus::protect(hello, key).payload == hello.payload, "Hello stays clear");

    using namespace nexus::mackeys;
    expect(toEvdev(0x12) == 2 && toEvdev(0x00) == 30 && toEvdev(0x31) == 57, "1, A, Space");
    expect(fromEvdev(29) == 0x3B && fromEvdev(125) == 0x37, "Ctrl and Super");
    expect(swapCommandAndControl(*fromEvdev(29)) == 0x37, "Ctrl goes out as Command");
    expect(swapModifiers(kShift | kCommand | kCaps) == (kShift | kControl | kCaps), "modifier swap");
    expect(isLanguageSwitch(57, kCommand), "Super+Space");
    expect(isLanguageSwitch(56, kShift | kOption), "Shift+Alt");
    expect(!isLanguageSwitch(57, kControl), "Ctrl+Space is not a switch");
    for (int mac = 0; mac < 0x80; ++mac) {
        if (auto evdev = toEvdev(static_cast<std::uint16_t>(mac))) {
            expect(fromEvdev(*evdev).has_value(), "every mapped key maps back");
        }
    }
    expect(nexus::hevcHasKeyframe({0, 0, 0, 1, 0x40, 1, 0, 0, 1, 0x26, 1}), "IDR_W_RADL is a keyframe");
    expect(!nexus::hevcHasKeyframe({0, 0, 0, 1, 0x02, 1}), "a trail picture is not");
    std::cout << checks << " checks passed\n";
    return 0;
}
