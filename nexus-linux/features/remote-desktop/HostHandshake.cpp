#include "HostHandshake.hpp"

#include <arpa/inet.h>

#include <algorithm>
#include <cctype>

namespace nexus {

std::string addressSlot(const sockaddr_in& address) {
    char text[INET_ADDRSTRLEN] = {};
    inet_ntop(AF_INET, &address.sin_addr, text, sizeof text);
    return std::string(text) + ":" + std::to_string(ntohs(address.sin_port));
}

bool sameAddress(const sockaddr_in& left, const sockaddr_in& right) {
    return left.sin_addr.s_addr == right.sin_addr.s_addr && left.sin_port == right.sin_port;
}

HostHandshake::HelloOutcome HostHandshake::hello(const DesktopPacket& packet, const sockaddr_in& from, bool displayHost,
    const Resolve& resolve, const KeyFor& keyFor, std::uint32_t session, std::int64_t nowMs) {
    HelloOutcome outcome;
    const auto read = readHello(packet.payload);
    if (!read) {
        return outcome;
    }
    std::string id = resolve ? resolve(read->first) : read->first;
    std::transform(id.begin(), id.end(), id.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    const Bytes hostNonce = handshakeNonce();
    const std::optional<DesktopKey> key = keyFor ? keyFor(id, handshakeContext(read->second, hostNonce)) : std::nullopt;
    const bool wantsDisplay = (packet.flags & DesktopPacket::kVirtualDisplay) != 0 && packet.width >= 640 && packet.height >= 480;
    if (!key || (displayHost && !wantsDisplay)) {
        outcome.reply = Reply::Reject;
        outcome.packet.kind = DesktopKind::Reject;
        return outcome;
    }
    Challenge challenge;
    challenge.key = *key;
    challenge.id = id;
    challenge.session = session;
    challenge.width = std::min<int>(packet.width, 3840) & ~1;
    challenge.height = std::min<int>(packet.height, 2160) & ~1;
    challenge.madeMs = nowMs;
    const std::string slot = addressSlot(from);
    {
        std::lock_guard<std::mutex> guard(lock_);
        for (auto it = challenges_.begin(); it != challenges_.end();) {
            it = nowMs - it->second.madeMs >= kChallengeMs ? challenges_.erase(it) : std::next(it);
        }
        if (challenges_.size() >= kMaxChallenges && challenges_.count(slot) == 0) {
            return outcome;
        }
        challenges_[slot] = challenge;
    }
    outcome.reply = Reply::Challenge;
    outcome.packet.kind = DesktopKind::Challenge;
    outcome.packet.session = session;
    outcome.packet.payload = hostNonce;
    return outcome;
}

std::optional<HostHandshake::Challenge> HostHandshake::answer(const DesktopPacket& packet, const sockaddr_in& from, std::int64_t nowMs) {
    std::lock_guard<std::mutex> guard(lock_);
    const auto found = challenges_.find(addressSlot(from));
    if (found == challenges_.end() || found->second.session != packet.session || nowMs - found->second.madeMs >= kChallengeMs) {
        return std::nullopt;
    }
    if (!reveal(packet, found->second.key)) {
        return std::nullopt;
    }
    Challenge proved = found->second;
    challenges_.erase(found);
    return proved;
}

void HostHandshake::keepOnly(const std::function<bool(const std::string& id)>& trusted) {
    std::lock_guard<std::mutex> guard(lock_);
    for (auto it = challenges_.begin(); it != challenges_.end();) {
        it = trusted(it->second.id) ? std::next(it) : challenges_.erase(it);
    }
}

void HostHandshake::clear() {
    std::lock_guard<std::mutex> guard(lock_);
    challenges_.clear();
}

std::size_t HostHandshake::waiting() const {
    std::lock_guard<std::mutex> guard(lock_);
    return challenges_.size();
}

Admission admit(const std::optional<std::pair<sockaddr_in, std::string>>& holder, const sockaddr_in& from, const std::string& id) {
    if (!holder) {
        return Admission::Admit;
    }
    if (sameAddress(holder->first, from) && holder->second == id) {
        return Admission::Again;
    }
    return holder->second != id ? Admission::Busy : Admission::Admit;
}

bool fromViewer(const std::optional<std::pair<sockaddr_in, std::uint32_t>>& holder, const sockaddr_in& from, std::uint32_t session) {
    return holder && sameAddress(holder->first, from) && holder->second == session;
}

}
