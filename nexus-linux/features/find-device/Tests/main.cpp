#include "FindTone.hpp"
#include "Presence.hpp"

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

}

int main() {
    const auto pcm = nexus::findTonePcm();
    expect(pcm.size() == 48000u * 20u, "20 s at 48 kHz");
    expect(pcm[480] != 0, "sound at 10 ms");
    expect(pcm[static_cast<std::size_t>(0.4 * 48000)] == 0, "silence at 0.4 s");
    const auto wav = nexus::findToneWave();
    expect(wav.size() == 44 + pcm.size() * 2, "WAV size");
    expect(wav[0] == 'R' && wav[8] == 'W' && wav[36] == 'd', "RIFF WAVE data header");

    std::array<std::uint8_t, 16> id{};
    for (int index = 0; index < 16; ++index) id[static_cast<std::size_t>(index)] = static_cast<std::uint8_t>(index);
    const auto payload = nexus::encodePresence(id, 0x1234, {{192, 168, 2, 36}, {10, 0, 0, 1}}, "test");
    expect(payload.size() == 21 + 8 + 4, "payload size");
    expect(payload[0] == 2 && payload[1] == 3 && payload[18] == 0x12 && payload[19] == 0x34 && payload[20] == 2, "payload header");
    const auto parsed = nexus::parsePresence(payload);
    expect(parsed && parsed->platform == "linux" && parsed->name == "test" && parsed->port == 0x1234, "payload round trip");
    expect(parsed->hosts.size() == 2 && parsed->hosts[0] == "192.168.2.36", "addresses");
    expect(parsed->id == id, "id bytes");

    std::vector<std::uint8_t> legacy = {1};
    legacy.insert(legacy.end(), id.begin(), id.end());
    legacy.push_back('M');
    const auto old = nexus::parsePresence(legacy);
    expect(old && old->platform == "macos" && old->name == "M", "legacy form");
    expect(!nexus::parsePresence({2, 3, 1}), "short payload");

    expect(nexus::publishAddress("enp5s0", {192, 168, 2, 36}), "a LAN address");
    expect(!nexus::publishAddress("docker0", {172, 17, 0, 1}), "docker");
    expect(!nexus::publishAddress("enp5s0", {169, 254, 1, 1}), "link-local");
    expect(nexus::primaryAddress("enp5s0", {192, 168, 2, 36}) && !nexus::primaryAddress("tailscale0", {100, 64, 1, 1}), "primary first");

    expect(nexus::bytesFromHex("00ff10").size() == 3 && nexus::bytesFromHex("00ff10")[1] == 0xff, "hex");
    expect(nexus::bytesFromHex("0g").empty(), "bad hex");

    nexus::FindAssembler assembler;
    std::vector<std::uint8_t> first(100, 7);
    std::vector<std::uint8_t> rest(60, 8);
    expect(!assembler.write(0, first), "a part is not whole");
    const auto whole = assembler.write(100, rest);
    expect(whole && whole->size() == 155 && (*whole)[99] == 7 && (*whole)[100] == 8, "155 bytes reassembled");
    std::cout << checks << " checks passed\n";
    return 0;
}
