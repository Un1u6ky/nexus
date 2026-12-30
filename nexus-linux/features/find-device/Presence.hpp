#pragma once

#include <array>
#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace nexus {

// Bluetooth LE identity shared by every Nexus app.
inline constexpr const char* kNearbyService = "e7584e58-5553-426c-4500-4e6578757301";
inline constexpr const char* kNearbyInfo = "e7584e58-5553-426c-4500-4e6578757302";
inline constexpr const char* kNearbyFind = "e7584e58-5553-426c-4500-4e6578757303";
// On an iPhone this PC is linked to (for its notifications): this PC writes its presence there and subscribes;
// the phone sends Find device as notifications on it.
inline constexpr const char* kNearbyLink = "e7584e58-5553-426c-4500-4e6578757304";
inline constexpr std::uint8_t kLinkFindMark = 0x46;
inline constexpr std::uint16_t kNearbyCompany = 0x4E58;
inline constexpr std::uint8_t kLinuxPlatform = 3;
inline constexpr std::size_t kFindPacket = 155;

using Ipv4 = std::array<std::uint8_t, 4>;

// Presence payload version 2: [2][platform][id 16][port BE][n][n IPv4][UTF-8 name].
std::vector<std::uint8_t> encodePresence(const std::array<std::uint8_t, 16>& id, std::uint16_t port, const std::vector<Ipv4>& addresses, const std::string& name, std::uint8_t platform = kLinuxPlatform);
std::vector<std::uint8_t> shortPresence(const std::vector<std::uint8_t>& payload);

struct Presence {
    std::array<std::uint8_t, 16> id{};
    std::string platform;
    std::string name;
    std::vector<std::string> hosts;
    std::uint16_t port = 0;
};

// Reads version 2 or the older [platform][id 16][name] form.
std::optional<Presence> parsePresence(const std::vector<std::uint8_t>& data);
// Only compact v2 records from Windows are accepted on the local Link characteristic.
std::optional<Presence> windowsLinkPresence(const std::vector<std::uint8_t>& data);
std::string platformFromCode(std::uint8_t code);

// Which local IPv4 addresses go into the payload, as on Windows.
bool publishAddress(const std::string& interfaceName, const Ipv4& address);
bool primaryAddress(const std::string& interfaceName, const Ipv4& address);

std::vector<std::uint8_t> bytesFromHex(const std::string& hex);

// Long Bluetooth writes arrive in pieces with an offset; the packet is whole at 155 bytes.
class FindAssembler {
public:
    std::optional<std::vector<std::uint8_t>> write(std::size_t offset, const std::vector<std::uint8_t>& piece);
    bool empty() const { return buffer_.empty(); }

private:
    std::vector<std::uint8_t> buffer_;
};

// A Find packet notified in pieces: "F", the piece, the count, then the bytes. Piece 0 starts over.
class LinkFind {
public:
    std::optional<std::vector<std::uint8_t>> add(const std::vector<std::uint8_t>& piece);

private:
    std::vector<std::optional<std::vector<std::uint8_t>>> pieces_;
};

// One assembler per sender (a BlueZ device path). At most kSenders are held at once, a packet not finished
// within kKeepMs is dropped, and forget() drops a sender that disconnected. Before, the map grew by one
// entry for every new device path and was never cleared.
class FindWrites {
public:
    static constexpr std::size_t kSenders = 8;
    static constexpr std::int64_t kKeepMs = 30000;

    std::optional<std::vector<std::uint8_t>> write(const std::string& sender, std::size_t offset, const std::vector<std::uint8_t>& piece, std::int64_t nowMs);
    void forget(const std::string& sender) { entries_.erase(sender); }
    std::size_t size() const { return entries_.size(); }

private:
    struct Entry {
        FindAssembler assembler;
        std::int64_t started = 0;
    };
    std::map<std::string, Entry> entries_;
};

}
