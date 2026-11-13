#include "Packet.hpp"

#include <algorithm>
#include <array>
#include <cctype>

#include <arpa/inet.h>

namespace nexus {
namespace {

void put16(Bytes& out, std::size_t at, std::uint16_t value) {
    out[at] = static_cast<std::uint8_t>(value >> 8);
    out[at + 1] = static_cast<std::uint8_t>(value);
}

void put32(Bytes& out, std::size_t at, std::uint32_t value) {
    for (int index = 0; index < 4; ++index) {
        out[at + static_cast<std::size_t>(index)] = static_cast<std::uint8_t>(value >> (24 - 8 * index));
    }
}

std::uint16_t get16(const std::uint8_t* data) {
    return static_cast<std::uint16_t>((data[0] << 8) | data[1]);
}

std::uint32_t get32(const std::uint8_t* data) {
    return (static_cast<std::uint32_t>(data[0]) << 24) | (static_cast<std::uint32_t>(data[1]) << 16) | (static_cast<std::uint32_t>(data[2]) << 8) | data[3];
}

struct Tables {
    std::array<std::uint8_t, 512> exp{};
    std::array<std::uint8_t, 256> log{};
    Tables() {
        int value = 1;
        for (int index = 0; index < 255; ++index) {
            exp[static_cast<std::size_t>(index)] = static_cast<std::uint8_t>(value);
            log[static_cast<std::size_t>(value)] = static_cast<std::uint8_t>(index);
            value <<= 1;
            if (value & 0x100) {
                value ^= 0x11d;
            }
        }
        for (int index = 255; index < 512; ++index) {
            exp[static_cast<std::size_t>(index)] = exp[static_cast<std::size_t>(index - 255)];
        }
    }
};

const Tables& tables() {
    static const Tables value;
    return value;
}

void xorInto(Bytes& acc, const Bytes& part) {
    if (acc.size() < part.size()) {
        acc.resize(part.size(), 0);
    }
    for (std::size_t offset = 0; offset < part.size(); ++offset) {
        acc[offset] ^= part[offset];
    }
}

void xorMul(Bytes& acc, const Bytes& part, std::uint8_t coef) {
    if (acc.size() < part.size()) {
        acc.resize(part.size(), 0);
    }
    for (std::size_t offset = 0; offset < part.size(); ++offset) {
        acc[offset] ^= gf256::mul(part[offset], coef);
    }
}

DesktopPacket parityLike(const DesktopPacket& first, DesktopKind kind, int finalLength, const Bytes& body) {
    DesktopPacket packet = first;
    packet.kind = kind;
    packet.payload.assign(2 + body.size(), 0);
    packet.payload[0] = static_cast<std::uint8_t>(finalLength >> 8);
    packet.payload[1] = static_cast<std::uint8_t>(finalLength);
    std::copy(body.begin(), body.end(), packet.payload.begin() + 2);
    return packet;
}

}

namespace gf256 {
std::uint8_t exp(int index) {
    return tables().exp[static_cast<std::size_t>(index)];
}
std::uint8_t mul(std::uint8_t left, std::uint8_t right) {
    if (left == 0 || right == 0) {
        return 0;
    }
    return tables().exp[static_cast<std::size_t>(tables().log[left] + tables().log[right])];
}
std::uint8_t inv(std::uint8_t value) {
    return tables().exp[static_cast<std::size_t>(255 - tables().log[value])];
}
}

Bytes DesktopPacket::header() const {
    Bytes out(kHeaderSize, 0);
    out[0] = 'N';
    out[1] = 'X';
    out[2] = 'R';
    out[3] = 'D';
    out[4] = 1;
    out[5] = static_cast<std::uint8_t>(kind);
    put16(out, 6, flags);
    put32(out, 8, session);
    put32(out, 12, frameId);
    put16(out, 16, fragmentIndex);
    put16(out, 18, fragmentCount);
    put32(out, 20, timestamp);
    put16(out, 24, width);
    put16(out, 26, height);
    return out;
}

Bytes DesktopPacket::encode() const {
    Bytes out = header();
    out.insert(out.end(), payload.begin(), payload.end());
    return out;
}

std::optional<DesktopPacket> DesktopPacket::decode(const std::uint8_t* data, std::size_t size) {
    if (size < static_cast<std::size_t>(kHeaderSize) || data[0] != 'N' || data[1] != 'X' || data[2] != 'R' || data[3] != 'D' || data[4] != 1) {
        return std::nullopt;
    }
    if (data[5] < 1 || data[5] > 15) {
        return std::nullopt;
    }
    DesktopPacket packet;
    packet.kind = static_cast<DesktopKind>(data[5]);
    packet.flags = get16(data + 6);
    packet.session = get32(data + 8);
    packet.frameId = get32(data + 12);
    packet.fragmentIndex = get16(data + 16);
    packet.fragmentCount = get16(data + 18);
    packet.timestamp = get32(data + 20);
    packet.width = get16(data + 24);
    packet.height = get16(data + 26);
    packet.payload.assign(data + kHeaderSize, data + size);
    return packet;
}

std::vector<DesktopPacket> DesktopPacket::protectedVideo(std::uint32_t session, std::uint32_t frameId, std::uint32_t timestamp, std::uint16_t width, std::uint16_t height, bool keyframe, const Bytes& payload) {
    const std::size_t chunks = std::max<std::size_t>(1, (payload.size() + kShardSize - 1) / kShardSize);
    const auto count = static_cast<std::uint16_t>(std::min<std::size_t>(chunks, 65535));
    std::vector<DesktopPacket> video(count);
    std::size_t offset = 0;
    for (std::uint16_t index = 0; index < count; ++index) {
        const std::size_t end = std::min(offset + kShardSize, payload.size());
        DesktopPacket& packet = video[index];
        packet.kind = DesktopKind::Video;
        packet.flags = keyframe ? kKeyframe : 0;
        packet.session = session;
        packet.frameId = frameId;
        packet.fragmentIndex = index;
        packet.fragmentCount = count;
        packet.timestamp = timestamp;
        packet.width = width;
        packet.height = height;
        if (offset < payload.size()) {
            packet.payload.assign(payload.begin() + static_cast<long>(offset), payload.begin() + static_cast<long>(end));
        }
        offset = end;
    }
    std::vector<DesktopPacket> packets;
    packets.reserve(count + 2 * ((count + kFecGroup - 1) / kFecGroup));
    for (std::size_t start = 0; start < video.size(); start += kFecGroup) {
        const std::size_t end = std::min(start + kFecGroup, video.size());
        Bytes xorSum;
        Bytes mixed;
        int finalLength = kShardSize;
        for (std::size_t index = start; index < end; ++index) {
            const DesktopPacket& packet = video[index];
            packets.push_back(packet);
            if (packet.fragmentIndex + 1 == packet.fragmentCount) {
                finalLength = static_cast<int>(packet.payload.size());
            }
            xorInto(xorSum, packet.payload);
            xorMul(mixed, packet.payload, gf256::exp(static_cast<int>(index - start)));
        }
        packets.push_back(parityLike(video[start], DesktopKind::Parity, finalLength, xorSum));
        packets.push_back(parityLike(video[start], DesktopKind::Parity2, finalLength, mixed));
    }
    return packets;
}

void FrameAssembler::begin(const DesktopPacket& packet) {
    active_ = true;
    frameId_ = packet.frameId;
    count_ = packet.fragmentCount;
    got_.assign(count_, false);
    parts_.assign(count_, Bytes());
    received_ = 0;
    parity_.clear();
    parity2_.clear();
    keyframe_ = packet.keyframe();
    picture_ = packet.picture();
    width_ = packet.width;
    height_ = packet.height;
    timestamp_ = packet.timestamp;
}

std::optional<AssembledFrame> FrameAssembler::ingest(const DesktopPacket& packet) {
    if ((packet.kind != DesktopKind::Video && packet.kind != DesktopKind::Parity && packet.kind != DesktopKind::Parity2) || packet.fragmentCount == 0 || packet.fragmentCount > 4096 || packet.fragmentIndex >= packet.fragmentCount) {
        return std::nullopt;
    }
    replaced_ = false;
    if (!sawFrame_ || newer(packet.frameId, latestId_)) {
        if (active_) {
            replaced_ = true;
        }
        begin(packet);
        sawFrame_ = true;
        latestId_ = packet.frameId;
    } else if (!active_ || packet.frameId != frameId_ || packet.fragmentCount != count_) {
        return std::nullopt;
    }
    if (packet.kind == DesktopKind::Parity) {
        parity_[packet.fragmentIndex] = packet.payload;
    } else if (packet.kind == DesktopKind::Parity2) {
        parity2_[packet.fragmentIndex] = packet.payload;
    } else if (!got_[packet.fragmentIndex]) {
        got_[packet.fragmentIndex] = true;
        parts_[packet.fragmentIndex] = packet.payload;
        ++received_;
    }
    keyframe_ = keyframe_ || packet.keyframe();
    picture_ = picture_ || packet.picture();
    if (packet.width != 0) width_ = packet.width;
    if (packet.height != 0) height_ = packet.height;
    timestamp_ = packet.timestamp;
    return complete();
}

std::optional<AssembledFrame> FrameAssembler::complete() {
    recover();
    if (received_ != count_) {
        return std::nullopt;
    }
    AssembledFrame frame;
    frame.id = frameId_;
    frame.keyframe = keyframe_;
    frame.picture = picture_;
    frame.width = width_;
    frame.height = height_;
    frame.timestamp = timestamp_;
    for (const auto& part : parts_) {
        frame.payload.insert(frame.payload.end(), part.begin(), part.end());
    }
    active_ = false;
    return frame;
}

Bytes FrameAssembler::trim(Bytes recovered, int missing, int declared) const {
    const std::size_t length = missing == count_ - 1 ? std::min<std::size_t>(static_cast<std::size_t>(declared), recovered.size()) : std::min<std::size_t>(DesktopPacket::kShardSize, recovered.size());
    recovered.resize(length);
    return recovered;
}

void FrameAssembler::recover() {
    for (int start = 0; start < count_; start += DesktopPacket::kFecGroup) {
        const int end = std::min(start + DesktopPacket::kFecGroup, static_cast<int>(count_));
        std::vector<int> holes;
        for (int index = start; index < end; ++index) {
            if (!got_[static_cast<std::size_t>(index)]) holes.push_back(index);
        }
        const auto first = parity_.find(start);
        const auto second = parity2_.find(start);
        if (holes.size() == 1 && first != parity_.end() && first->second.size() >= 2) {
            const int missing = holes[0];
            const int declared = (first->second[0] << 8) | first->second[1];
            Bytes recovered(first->second.begin() + 2, first->second.end());
            for (int index = start; index < end; ++index) {
                if (index != missing) xorInto(recovered, parts_[static_cast<std::size_t>(index)]);
            }
            parts_[static_cast<std::size_t>(missing)] = trim(recovered, missing, declared);
            got_[static_cast<std::size_t>(missing)] = true;
            ++received_;
        } else if (holes.size() == 1 && second != parity2_.end() && second->second.size() >= 2) {
            const int missing = holes[0];
            const int declared = (second->second[0] << 8) | second->second[1];
            Bytes mixed(second->second.begin() + 2, second->second.end());
            for (int index = start; index < end; ++index) {
                if (index != missing) xorMul(mixed, parts_[static_cast<std::size_t>(index)], gf256::exp(index - start));
            }
            const std::uint8_t inverse = gf256::inv(gf256::exp(missing - start));
            for (auto& value : mixed) value = gf256::mul(value, inverse);
            parts_[static_cast<std::size_t>(missing)] = trim(mixed, missing, declared);
            got_[static_cast<std::size_t>(missing)] = true;
            ++received_;
        } else if (holes.size() == 2 && first != parity_.end() && second != parity2_.end() && first->second.size() >= 2 && second->second.size() >= 2) {
            const int leftIndex = holes[0];
            const int rightIndex = holes[1];
            const int declared = (first->second[0] << 8) | first->second[1];
            Bytes sum(first->second.begin() + 2, first->second.end());
            Bytes weighted(second->second.begin() + 2, second->second.end());
            for (int index = start; index < end; ++index) {
                if (index == leftIndex || index == rightIndex) continue;
                xorInto(sum, parts_[static_cast<std::size_t>(index)]);
                xorMul(weighted, parts_[static_cast<std::size_t>(index)], gf256::exp(index - start));
            }
            const std::uint8_t leftCoef = gf256::exp(leftIndex - start);
            const std::uint8_t rightCoef = gf256::exp(rightIndex - start);
            const std::uint8_t denom = gf256::inv(static_cast<std::uint8_t>(leftCoef ^ rightCoef));
            const std::size_t width = std::max(sum.size(), weighted.size());
            Bytes left(width);
            Bytes right(width);
            for (std::size_t offset = 0; offset < width; ++offset) {
                const std::uint8_t p = offset < sum.size() ? sum[offset] : 0;
                const std::uint8_t q = offset < weighted.size() ? weighted[offset] : 0;
                left[offset] = gf256::mul(static_cast<std::uint8_t>(q ^ gf256::mul(p, rightCoef)), denom);
                right[offset] = static_cast<std::uint8_t>(p ^ left[offset]);
            }
            parts_[static_cast<std::size_t>(leftIndex)] = trim(left, leftIndex, declared);
            parts_[static_cast<std::size_t>(rightIndex)] = trim(right, rightIndex, declared);
            got_[static_cast<std::size_t>(leftIndex)] = true;
            got_[static_cast<std::size_t>(rightIndex)] = true;
            received_ += 2;
        }
    }
}

bool hevcHasKeyframe(const Bytes& data) {
    for (std::size_t index = 0; index + 3 < data.size(); ++index) {
        if (data[index] == 0 && data[index + 1] == 0 && data[index + 2] == 1) {
            const int type = (data[index + 3] >> 1) & 0x3f;
            if (type >= 16 && type <= 21) {
                return true;
            }
        }
    }
    return false;
}

Bytes probeRequest(const std::string& id, const std::uint8_t* publicKey) {
    Bytes payload(id.begin(), id.end());
    payload.insert(payload.end(), publicKey, publicKey + 65);
    return payload;
}

Bytes probeReply(const std::string& id, const std::string& mode) {
    Bytes payload(id.begin(), id.end());
    payload.insert(payload.end(), mode.begin(), mode.end());
    return payload;
}

std::optional<std::pair<std::string, std::string>> probeAnswer(const Bytes& payload) {
    if (payload.size() < 36 || payload.size() > 64) {
        return std::nullopt;
    }
    std::string id(payload.begin(), payload.begin() + 36);
    for (std::size_t index = 0; index < id.size(); ++index) {
        const char c = id[index];
        const bool dash = index == 8 || index == 13 || index == 18 || index == 23;
        if (dash ? c != '-' : !std::isxdigit(static_cast<unsigned char>(c))) {
            return std::nullopt;
        }
        id[index] = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    return std::make_pair(id, std::string(payload.begin() + 36, payload.end()));
}

std::vector<std::string> probeHosts(const std::string& host) {
    std::vector<std::string> hosts;
    std::size_t start = 0;
    while (start <= host.size()) {
        std::size_t end = host.find(',', start);
        if (end == std::string::npos) end = host.size();
        std::string part = host.substr(start, end - start);
        part.erase(0, part.find_first_not_of(' '));
        part.erase(part.find_last_not_of(' ') + 1);
        in_addr parsed{};
        if (!part.empty() && ::inet_pton(AF_INET, part.c_str(), &parsed) == 1) {
            hosts.push_back(part);
        }
        start = end + 1;
    }
    return hosts;
}

}
