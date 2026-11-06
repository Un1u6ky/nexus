#pragma once

#include "Seal.hpp"

#include <array>
#include <cstdint>
#include <functional>
#include <optional>
#include <set>
#include <string>

namespace nexus {

// Shared pointer on UDP 47621, the same bytes as Mac and Windows: an NXSK announcement in
// the clear (90 bytes) and NXSE packets sealed with the device key around a 40-byte NXSP.
inline constexpr int kPointerPort = 47621;

using DeviceId = std::array<std::uint8_t, 16>;

struct Announcement {
    DeviceId id{};
    int width = 0;
    int height = 0;
    std::array<std::uint8_t, 65> publicKey{};
};

Bytes encodeAnnouncement(const DeviceId& id, int width, int height, const std::array<std::uint8_t, 65>& publicKey);
std::optional<Announcement> readAnnouncement(const std::uint8_t* data, std::size_t size);
// NXSE ‖ nonce ‖ cipher ‖ tag, with the four bytes NXSE as the extra data.
Bytes sealPointer(const DesktopKey& key, const Bytes& packet);
std::optional<Bytes> openPointer(const DesktopKey& key, const std::uint8_t* data, std::size_t size);

// The wheel: Linux reports 120 per notch with down positive; the wire uses the Windows sign,
// up positive. A Mac scrolls the natural way, so its sign turns over again.
int wheelToWire(int linuxValue120, bool naturalPeer);

// Keys pressed on the wire. Holds what is down so it can all be let go at once.
class KeyInjector {
public:
    explicit KeyInjector(std::function<void(int evdev, bool down)> press) : press_(std::move(press)) {}
    // A Mac key code with its modifier mask, as sent by a Mac, Windows, or Linux computer.
    void key(std::uint16_t mac, bool down, std::uint8_t modifiers);
    void releaseAll();

private:
    void sync(std::uint8_t modifiers);
    std::function<void(int, bool)> press_;
    std::set<int> held_;
};

// Turns local evdev keys into wire keys while the pointer is away: tracks modifiers,
// swaps Command and Control, and makes Super+Space or Shift+Alt the Mac Globe key.
class KeyReader {
public:
    struct WireKey {
        std::uint16_t mac = 0;
        bool down = false;
        std::uint8_t modifiers = 0;
    };
    std::vector<WireKey> key(int evdev, bool down);
    std::vector<WireKey> releaseAll();
    std::uint8_t modifiers() const;

private:
    std::set<int> down_;
    bool swallow_ = false;
};

}
