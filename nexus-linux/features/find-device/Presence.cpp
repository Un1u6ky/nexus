#include "Presence.hpp"

#include <algorithm>
#include <cctype>

namespace nexus {
namespace {

std::string lower(std::string text) {
    std::transform(text.begin(), text.end(), text.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    return text;
}

bool startsWith(const std::string& text, const char* prefix) {
    return text.rfind(prefix, 0) == 0;
}

}

std::vector<std::uint8_t> encodePresence(const std::array<std::uint8_t, 16>& id, std::uint16_t port, const std::vector<Ipv4>& addresses, const std::string& name, std::uint8_t platform) {
    const std::size_t count = std::min<std::size_t>(addresses.size(), 8);
    std::vector<std::uint8_t> out;
    out.reserve(21 + count * 4 + name.size());
    out.push_back(2);
    out.push_back(platform);
    out.insert(out.end(), id.begin(), id.end());
    out.push_back(static_cast<std::uint8_t>(port >> 8));
    out.push_back(static_cast<std::uint8_t>(port));
    out.push_back(static_cast<std::uint8_t>(count));
    for (std::size_t index = 0; index < count; ++index) {
        out.insert(out.end(), addresses[index].begin(), addresses[index].end());
    }
    out.insert(out.end(), name.begin(), name.end());
    return out;
}

std::vector<std::uint8_t> shortPresence(const std::vector<std::uint8_t>& payload) {
    if (payload.size() < 21 || payload[0] != 2 || payload[1] != kLinuxPlatform ||
        std::all_of(payload.begin() + 2, payload.begin() + 18, [](auto byte) { return byte == 0; })) return {};
    std::vector<std::uint8_t> brief(payload.begin(), payload.begin() + 21);
    brief[20] = 0;
    return brief;
}

std::string platformFromCode(std::uint8_t code) {
    switch (code) {
    case 1: return "macos";
    case 2: return "windows";
    case 3: return "linux";
    case 4: return "ios";
    case 5: return "android";
    default: return "windows";
    }
}

std::optional<Presence> parsePresence(const std::vector<std::uint8_t>& data) {
    Presence presence;
    if (data.size() >= 2 && data[0] == 2 && data[1] >= 1 && data[1] <= 5) {
        if (data.size() < 21) {
            return std::nullopt;
        }
        const std::size_t count = data[20];
        const std::size_t body = 21 + count * 4;
        if (count > 8 || data.size() < body) {
            return std::nullopt;
        }
        std::copy(data.begin() + 2, data.begin() + 18, presence.id.begin());
        presence.platform = platformFromCode(data[1]);
        presence.port = static_cast<std::uint16_t>((data[18] << 8) | data[19]);
        for (std::size_t index = 0; index < count; ++index) {
            const std::size_t at = 21 + index * 4;
            presence.hosts.push_back(std::to_string(data[at]) + "." + std::to_string(data[at + 1]) + "." + std::to_string(data[at + 2]) + "." + std::to_string(data[at + 3]));
        }
        presence.name.assign(data.begin() + static_cast<long>(body), data.end());
        return presence;
    }
    if (data.size() < 17) {
        return std::nullopt;
    }
    presence.platform = platformFromCode(data[0]);
    std::copy(data.begin() + 1, data.begin() + 17, presence.id.begin());
    presence.name.assign(data.begin() + 17, data.end());
    return presence;
}

std::optional<Presence> windowsLinkPresence(const std::vector<std::uint8_t>& data) {
    if (data.size() != 21 || data[0] != 2 || data[1] != 2 || data[20] != 0) return std::nullopt;
    return parsePresence(data);
}

bool publishAddress(const std::string& interfaceName, const Ipv4& address) {
    const std::string name = lower(interfaceName);
    if (address[0] == 127 || address[0] == 0 || (address[0] == 169 && address[1] == 254)) {
        return false;
    }
    if (address[0] == 198 && (address[1] == 18 || address[1] == 19)) {
        return false;
    }
    for (const char* skip : {"docker", "br-", "veth", "virbr", "vbox", "vmnet", "lxc", "lxd", "podman", "cni", "flannel", "kube"}) {
        if (startsWith(name, skip)) {
            return false;
        }
    }
    return true;
}

bool primaryAddress(const std::string& interfaceName, const Ipv4& address) {
    const std::string name = lower(interfaceName);
    for (const char* mesh : {"tailscale", "zt", "wg", "tun", "tap", "ham", "radmin"}) {
        if (startsWith(name, mesh)) {
            return false;
        }
    }
    const bool privateLan = address[0] == 10 || (address[0] == 172 && address[1] >= 16 && address[1] <= 31) || (address[0] == 192 && address[1] == 168);
    return privateLan;
}

std::vector<std::uint8_t> bytesFromHex(const std::string& hex) {
    std::vector<std::uint8_t> out;
    if (hex.size() % 2 != 0) {
        return out;
    }
    const auto digit = [](char c) -> int {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return c - 'a' + 10;
        if (c >= 'A' && c <= 'F') return c - 'A' + 10;
        return -1;
    };
    for (std::size_t index = 0; index < hex.size(); index += 2) {
        const int high = digit(hex[index]);
        const int low = digit(hex[index + 1]);
        if (high < 0 || low < 0) {
            return {};
        }
        out.push_back(static_cast<std::uint8_t>(high * 16 + low));
    }
    return out;
}

std::optional<std::vector<std::uint8_t>> FindAssembler::write(std::size_t offset, const std::vector<std::uint8_t>& piece) {
    if (offset == 0) {
        buffer_.clear();
    }
    if (offset > buffer_.size() || offset > kFindPacket) {
        buffer_.clear();
        return std::nullopt;
    }
    buffer_.resize(offset);
    buffer_.insert(buffer_.end(), piece.begin(), piece.end());
    if (buffer_.size() < kFindPacket) {
        return std::nullopt;
    }
    std::vector<std::uint8_t> packet(buffer_.begin(), buffer_.begin() + kFindPacket);
    buffer_.clear();
    return packet;
}


std::optional<std::vector<std::uint8_t>> LinkFind::add(const std::vector<std::uint8_t>& piece) {
    if (piece.size() < 4 || piece[0] != kLinkFindMark || piece[2] == 0 || piece[1] >= piece[2]) {
        return std::nullopt;
    }
    if (piece[1] == 0 || pieces_.size() != piece[2]) {
        pieces_.assign(piece[2], std::nullopt);
    }
    pieces_[piece[1]] = std::vector<std::uint8_t>(piece.begin() + 3, piece.end());
    std::vector<std::uint8_t> packet;
    for (const auto& part : pieces_) {
        if (!part) {
            return std::nullopt;
        }
        packet.insert(packet.end(), part->begin(), part->end());
    }
    pieces_.clear();
    if (packet.size() > 512) {
        return std::nullopt;
    }
    return packet;
}

std::optional<std::vector<std::uint8_t>> FindWrites::write(const std::string& sender, std::size_t offset, const std::vector<std::uint8_t>& piece, std::int64_t nowMs) {
    for (auto it = entries_.begin(); it != entries_.end();) {
        it = nowMs - it->second.started >= kKeepMs ? entries_.erase(it) : std::next(it);
    }
    auto found = entries_.find(sender);
    if (found == entries_.end()) {
        if (offset != 0) {
            return std::nullopt;
        }
        if (entries_.size() >= kSenders) {
            entries_.erase(std::min_element(entries_.begin(), entries_.end(), [](const auto& a, const auto& b) { return a.second.started < b.second.started; }));
        }
        found = entries_.emplace(sender, Entry{}).first;
    }
    if (offset == 0) {
        found->second.started = nowMs;
    }
    auto packet = found->second.assembler.write(offset, piece);
    if (packet || found->second.assembler.empty()) {
        entries_.erase(found);
    }
    return packet;
}

}
