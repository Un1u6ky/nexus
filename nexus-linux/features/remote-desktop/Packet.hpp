#pragma once

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace nexus {

using Bytes = std::vector<std::uint8_t>;

// NXRD, the remote desktop packet shared with Mac and Windows. A port of Packet.cs, byte for byte.
enum class DesktopKind : std::uint8_t {
    Video = 1,
    RequestKeyframe = 2,
    MouseMove = 3,
    MouseButton = 4,
    Key = 5,
    Hello = 6,
    Accept = 7,
    Reject = 8,
    Scroll = 9,
    Parity = 10,
    Parity2 = 11,
    Trace = 12,
    Cursor = 13,
    // A viewer asks a trusted computer at a known address whether it shares its screen. Mesh networks carry no mDNS.
    Probe = 14,
    // The answer to a probe: the host's id and its mode.
    Present = 15,
    // The host's answer to a hello: its nonce, open. Nothing changes on the host until the viewer proves the key.
    Challenge = 16,
    // The viewer's answer to a challenge, sealed with the new session key. It proves the viewer holds the key.
    Answer = 17,
    // Sealed, from the viewer every 2 seconds and answered by the host. A host that hears nothing for 10 seconds
    // lets the viewer go.
    Keepalive = 18,
};

struct DesktopPacket {
    static constexpr int kHeaderSize = 28;
    // Version 2: a hello carries a rotating id and a nonce, and each session has its own key. Version 1 is dropped.
    static constexpr std::uint8_t kVersion = 2;
    static constexpr int kNonceSize = 16;
    static constexpr int kSealOverhead = 28;
    static constexpr int kMaxDatagram = 1200;
    static constexpr int kMaxPayload = kMaxDatagram - kHeaderSize - kSealOverhead;
    static constexpr int kShardSize = kMaxPayload - 2;
    static constexpr int kFecGroup = 8;
    static constexpr std::uint16_t kKeyframe = 1;
    // Flag 2 once marked a JPEG still picture. Nothing sends or reads it now; keep the bit free.
    static constexpr std::uint16_t kNaturalScroll = 4;
    // On a Hello: the viewer asks for a new monitor; width and height are its screen in pixels.
    static constexpr std::uint16_t kVirtualDisplay = 8;
    static constexpr std::uint16_t kCursorPosition = 1;
    static constexpr std::uint16_t kCursorShape = 2;
    static constexpr std::uint16_t kCursorVisible = 4;

    DesktopKind kind = DesktopKind::Video;
    std::uint16_t flags = 0;
    std::uint32_t session = 0;
    std::uint32_t frameId = 0;
    std::uint16_t fragmentIndex = 0;
    std::uint16_t fragmentCount = 1;
    std::uint32_t timestamp = 0;
    std::uint16_t width = 0;
    std::uint16_t height = 0;
    Bytes payload;

    bool keyframe() const { return (flags & kKeyframe) != 0; }

    Bytes encode() const;
    Bytes header() const;
    static std::optional<DesktopPacket> decode(const std::uint8_t* data, std::size_t size);

    // A frame cut into 1142-byte shards, each group of 8 followed by an XOR and a GF(256) parity packet.
    static std::vector<DesktopPacket> protectedVideo(std::uint32_t session, std::uint32_t frameId, std::uint32_t timestamp, std::uint16_t width, std::uint16_t height, bool keyframe, const Bytes& payload);
};

// The probe payload: the viewer's id as 36 characters, then its 65-byte public key, as in a Hello.
Bytes probeRequest(const std::string& id, const std::uint8_t* publicKey);
// The answer payload: the host's id as 36 characters, then its mode, empty or "display".
Bytes probeReply(const std::string& id, const std::string& mode);
// The host id in lower case and its mode, or nothing for a broken answer.
std::optional<std::pair<std::string, std::string>> probeAnswer(const Bytes& payload);
// The IPv4 addresses in a file-session host such as "192.168.1.10, 100.64.1.8".
std::vector<std::string> probeHosts(const std::string& host);

struct AssembledFrame {
    std::uint32_t id = 0;
    bool keyframe = false;
    std::uint16_t width = 0;
    std::uint16_t height = 0;
    std::uint32_t timestamp = 0;
    Bytes payload;
};

// Input numbers a host already applied: the newest one and the 128 before it. An older number is refused,
// so a sealed click or key recorded on the LAN cannot be sent again later in the same session.
class InputWindow {
public:
    static constexpr std::uint32_t kSize = 128;

    bool accept(std::uint32_t sequence) {
        if (!started_) {
            started_ = true;
            top_ = sequence;
            seen_.assign(kSize, false);
            seen_[sequence % kSize] = true;
            return true;
        }
        if (static_cast<std::int32_t>(sequence - top_) > 0) {
            const std::uint32_t step = sequence - top_;
            if (step >= kSize) {
                seen_.assign(kSize, false);
            } else {
                for (std::uint32_t next = top_ + 1; next != sequence; ++next) seen_[next % kSize] = false;
            }
            top_ = sequence;
            seen_[sequence % kSize] = true;
            return true;
        }
        if (top_ - sequence >= kSize) return false;
        if (seen_[sequence % kSize]) return false;
        seen_[sequence % kSize] = true;
        return true;
    }

    void reset() {
        started_ = false;
        top_ = 0;
        seen_.assign(kSize, false);
    }

private:
    bool started_ = false;
    std::uint32_t top_ = 0;
    std::vector<bool> seen_ = std::vector<bool>(kSize, false);
};

// Puts a frame back together, rebuilding up to two lost shards per group.
class FrameAssembler {
public:
    std::optional<AssembledFrame> ingest(const DesktopPacket& packet);
    bool replacedUnfinishedFrame() const { return replaced_; }
    static bool newer(std::uint32_t incoming, std::uint32_t current) { return static_cast<std::int32_t>(incoming - current) > 0; }

private:
    void begin(const DesktopPacket& packet);
    std::optional<AssembledFrame> complete();
    void recover();
    Bytes trim(Bytes recovered, int missing, int declared) const;

    bool active_ = false;
    bool sawFrame_ = false;
    bool replaced_ = false;
    std::uint32_t latestId_ = 0;
    std::uint32_t frameId_ = 0;
    std::uint16_t count_ = 0;
    std::vector<bool> got_;
    std::vector<Bytes> parts_;
    int received_ = 0;
    bool keyframe_ = false;
    std::uint16_t width_ = 0;
    std::uint16_t height_ = 0;
    std::uint32_t timestamp_ = 0;
    std::map<int, Bytes> parity_;
    std::map<int, Bytes> parity2_;
};

namespace gf256 {
std::uint8_t exp(int index);
std::uint8_t mul(std::uint8_t left, std::uint8_t right);
std::uint8_t inv(std::uint8_t value);
}

// HEVC Annex-B: is any NAL unit an IRAP picture (types 16 to 21)?
bool hevcHasKeyframe(const Bytes& annexB);

}
