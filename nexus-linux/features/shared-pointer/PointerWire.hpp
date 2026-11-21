#pragma once

#include "Seal.hpp"

#include <array>
#include <cstdint>
#include <functional>
#include <map>
#include <optional>
#include <set>
#include <string>

namespace nexus {

// Shared pointer on UDP 47621, the same bytes as Mac and Windows. Version 2: an NXSK announcement in the clear
// (41 bytes: rotating id, screen size, and the nonce of this run) and NXSE packets sealed with the key for the
// receiver's nonce around an 8-byte counter and a 40-byte NXSP. Nothing recorded opens after the receiver restarts,
// and a packet whose counter is not new is dropped.
inline constexpr int kPointerPort = 47621;
inline constexpr std::uint8_t kPointerVersion = 2;
inline constexpr std::size_t kPointerNonce = 16;
inline constexpr std::size_t kAnnouncementSize = 25 + kPointerNonce;
inline constexpr std::size_t kSealedPointer = 4 + 12 + 8 + 40 + 16;

using DeviceId = std::array<std::uint8_t, 16>;

struct Announcement {
    DeviceId id{};
    int width = 0;
    int height = 0;
    Bytes nonce;
};

Bytes encodeAnnouncement(const DeviceId& id, int width, int height, const Bytes& nonce);
std::optional<Announcement> readAnnouncement(const std::uint8_t* data, std::size_t size);
// The core's key context (nexus_udp_key) for packets to the computer whose announcement carried `nonce`.
Bytes pointerContext(const Bytes& nonce);
Bytes pointerNonce();
// NXSE ‖ nonce ‖ cipher ‖ tag, with the four bytes NXSE as the extra data. The cipher holds the counter
// (big-endian) and the 40-byte packet.
Bytes sealPointer(const DesktopKey& key, std::uint64_t counter, const Bytes& packet);
struct OpenedPointer {
    std::uint64_t counter = 0;
    Bytes packet;
};
std::optional<OpenedPointer> openPointer(const DesktopKey& key, const std::uint8_t* data, std::size_t size);

// The sender's counter: microseconds since 1970, and always more than the last one. It keeps growing across a
// restart of the sender, so the receiver keeps one number per device for as long as it runs.
class PointerCounter {
public:
    std::uint64_t next(std::uint64_t nowMicros);
    std::uint64_t next();

private:
    std::uint64_t last_ = 0;
};

// The receiver's side: the highest counter taken from each device. A packet that is not newer is dropped.
class PointerReplay {
public:
    bool fresh(const std::string& id, std::uint64_t counter);

private:
    std::map<std::string, std::uint64_t> last_;
};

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
