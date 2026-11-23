#pragma once

#include "Seal.hpp"

#include <netinet/in.h>

#include <cstdint>
#include <functional>
#include <map>
#include <mutex>
#include <optional>
#include <string>

namespace nexus {

// The host's side of the NXRD v2 handshake, without sockets or Qt, so it can be tested on its own.
// A Hello names a rotating id and a nonce; the core gives the session key only for a trusted device, and the
// host answers with a Challenge (its own nonce and a session number). Nothing else changes until the viewer
// answers sealed with that key. A recorded Hello sent again from anywhere gets a Challenge it cannot answer.
class HostHandshake {
public:
    static constexpr std::int64_t kChallengeMs = 10000;
    static constexpr std::size_t kMaxChallenges = 16;

    struct Challenge {
        DesktopKey key{};
        std::string id;
        std::uint32_t session = 0;
        int width = 0;
        int height = 0;
        std::int64_t madeMs = 0;
    };

    // The trusted device behind a rotating id, as the core resolves it.
    using Resolve = std::function<std::string(const std::string& rotating)>;
    // The core's key for this device and context, or nothing when it is not trusted.
    using KeyFor = std::function<std::optional<DesktopKey>(const std::string& id, const Bytes& context)>;

    enum class Reply { Ignore, Reject, Challenge };
    struct HelloOutcome {
        Reply reply = Reply::Ignore;
        // The packet to send back for Reject and Challenge.
        DesktopPacket packet;
    };
    // `displayHost`: this host offers a monitor and takes only a Hello that asks for one with a size.
    HelloOutcome hello(const DesktopPacket& packet, const sockaddr_in& from, bool displayHost, const Resolve& resolve,
        const KeyFor& keyFor, std::uint32_t session, std::int64_t nowMs);

    // The viewer's Answer: the challenge it proved, which is used up, or nothing.
    std::optional<Challenge> answer(const DesktopPacket& packet, const sockaddr_in& from, std::int64_t nowMs);

    // Drops challenges of devices that are no longer trusted.
    void keepOnly(const std::function<bool(const std::string& id)>& trusted);
    void clear();
    std::size_t waiting() const;

private:
    mutable std::mutex lock_;
    std::map<std::string, Challenge> challenges_;
};

std::string addressSlot(const sockaddr_in& address);
bool sameAddress(const sockaddr_in& left, const sockaddr_in& right);

// What a proved answer does when `holder` (its address and device id) holds the screen now.
enum class Admission {
    // The same viewer again, for example after its accept was lost: it moves to the new key.
    Again,
    // Another computer holds the screen.
    Busy,
    // Let in.
    Admit,
};
Admission admit(const std::optional<std::pair<sockaddr_in, std::string>>& holder, const sockaddr_in& from, const std::string& id);

// A sealed packet counts only from the address of the viewer that holds the screen, for its own session.
bool fromViewer(const std::optional<std::pair<sockaddr_in, std::uint32_t>>& holder, const sockaddr_in& from, std::uint32_t session);

}
