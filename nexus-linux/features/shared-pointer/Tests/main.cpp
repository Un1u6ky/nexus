#include "DropPlan.hpp"
#include "MacKeys.hpp"
#include "PointerWire.hpp"
#include "nexus.h"

#include <cstdlib>
#include <iostream>
#include <vector>

namespace {

int checks = 0;

void expect(bool value, const char* what) {
    ++checks;
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

}

int main() {
    nexus::DeviceId id{};
    for (int index = 0; index < 16; ++index) id[static_cast<std::size_t>(index)] = static_cast<std::uint8_t>(index * 17);
    std::array<std::uint8_t, 65> key{};
    key[0] = 4;
    const auto announce = nexus::encodeAnnouncement(id, 2560, 1440, key);
    expect(announce.size() == 90 && announce[5] == 0x0A && announce[6] == 0x00, "NXSK width big-endian");
    const auto back = nexus::readAnnouncement(announce.data(), announce.size());
    expect(back && back->id == id && back->width == 2560 && back->height == 1440 && back->publicKey[0] == 4, "NXSK round trip");

    std::uint8_t packet[40] = {};
    expect(nexus_pointer_encode(4, id.data(), 4, 9, 0, 0, 1, 1, -3, packet) == 0, "core encodes NXSP");
    expect(packet[32] == 0xFF && packet[33] == 0xFD, "scroll -3 at byte 32");
    nexus::DesktopKey secret{};
    secret[1] = 7;
    const auto sealed = nexus::sealPointer(secret, nexus::Bytes(packet, packet + 40));
    expect(sealed.size() == 72, "sealed pointer packet is 72 bytes");
    const auto opened = nexus::openPointer(secret, sealed.data(), sealed.size());
    expect(opened && opened->size() == 40 && (*opened)[5] == 4, "NXSE round trip");
    nexus::DesktopKey other{};
    expect(!nexus::openPointer(other, sealed.data(), sealed.size()), "another key cannot open it");

    int kind = 0, remote = 0, x = 0, y = 0;
    expect(nexus_pointer_step(0, 99, 10, 1, 0, 100, 50, 80, 40, 0, &kind, &remote, &x, &y) == 0 && kind == 1 && x == 0 && y == 20, "leaving right lands at the left of the other screen");

    expect(nexus::wheelToWire(120, false) == -120, "wheel down is negative on the wire");
    expect(nexus::wheelToWire(120, true) == 120, "a Mac turns it over");

    std::vector<std::pair<int, bool>> pressed;
    nexus::KeyInjector injector([&](int code, bool down) { pressed.emplace_back(code, down); });
    injector.key(0x08, true, nexus::mackeys::kCommand);
    expect(pressed.size() == 2 && pressed[0] == std::make_pair(29, true) && pressed[1] == std::make_pair(46, true), "Command+C from a Mac is Ctrl+C here");
    injector.releaseAll();
    expect(pressed.size() == 4, "everything held is let go");
    pressed.clear();
    injector.key(nexus::mackeys::kLanguage, true, 0);
    expect(pressed.size() == 4 && pressed[0] == std::make_pair(125, true) && pressed[1] == std::make_pair(57, true), "Globe is Super+Space");

    nexus::KeyReader reader;
    reader.key(29, true);
    const auto copy = reader.key(46, true);
    expect(copy.size() == 1 && copy[0].mac == 0x08 && copy[0].modifiers == nexus::mackeys::kCommand, "Ctrl+C goes out as Command+C");
    reader.releaseAll();
    reader.key(125, true);
    const auto language = reader.key(57, true);
    expect(language.size() == 2 && language[0].mac == nexus::mackeys::kLanguage, "Super+Space goes out as Globe");
    expect(reader.key(57, false).empty(), "the rest of the chord is swallowed");
    {
        using Kind = nexus::DropPlan::Kind;
        nexus::DropPlan plan;
        expect(!plan.held("mac", 0), "held without files waits");
        auto start = plan.ready("mac", {"/a"}, 10);
        expect(start && start->kind == Kind::Start && start->paths[0] == "/a", "files ready while held start the drag");
        auto drop = plan.released("mac");
        expect(drop && drop->kind == Kind::Drop, "button up drops");

        nexus::DropPlan early;
        expect(!early.ready("mac", {"/b"}, 0), "files before the pointer wait");
        auto later = early.held("mac", 4000);
        expect(later && later->kind == Kind::Start, "the pointer within 5 s starts with them");

        nexus::DropPlan late;
        late.ready("mac", {"/c"}, 0);
        expect(!late.held("mac", 6000), "files older than 5 s are not used");

        nexus::DropPlan quick;
        quick.held("mac", 0);
        expect(!quick.released("mac"), "an early release waits for the files");
        auto save = quick.ready("mac", {"/d"}, 100);
        expect(save && save->kind == Kind::Save, "then keeps them in the save folder");

        nexus::DropPlan back;
        back.held("mac", 0);
        back.ready("mac", {"/e"}, 0);
        auto cancel = back.left("mac");
        expect(cancel && cancel->kind == Kind::Cancel, "going back cancels the drag");
    }
    std::cout << checks << " checks passed\n";
    return 0;
}
