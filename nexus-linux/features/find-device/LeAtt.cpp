#include "LeAtt.hpp"

#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <fcntl.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

namespace nexus {

namespace {

// Linux Bluetooth sockets, without libbluetooth's headers.
constexpr int kAfBluetooth = 31;
constexpr int kProtoL2cap = 0;
constexpr unsigned short kAttCid = 4;
constexpr std::uint8_t kLePublic = 1;
constexpr std::uint8_t kLeRandom = 2;

struct BluetoothAddress {
    std::uint8_t bytes[6];
} __attribute__((packed));

struct L2capAddress {
    unsigned short family;
    unsigned short psm;
    BluetoothAddress address;
    unsigned short cid;
    std::uint8_t type;
};

void put16(AttBytes& out, std::uint16_t value) {
    out.push_back(static_cast<std::uint8_t>(value & 0xFF));
    out.push_back(static_cast<std::uint8_t>(value >> 8));
}

std::uint16_t get16(const AttBytes& in, std::size_t at) {
    return static_cast<std::uint16_t>(in[at] | (in[at + 1] << 8));
}

// The answer to the request just sent: an indication is confirmed, a notification skipped, and the
// peer's own MTU request answered on the way.
std::optional<AttBytes> answer(AttTransport& link, int timeoutMs) {
    for (int skipped = 0; skipped < 32; ++skipped) {
        auto pdu = link.receive(timeoutMs);
        if (!pdu || pdu->empty()) {
            return std::nullopt;
        }
        switch ((*pdu)[0]) {
        case att::kIndication:
            link.send({att::kConfirmation});
            continue;
        case att::kNotification:
            continue;
        case att::kMtuRequest: {
            AttBytes reply{att::kMtuResponse};
            put16(reply, att::kWantedMtu);
            link.send(reply);
            continue;
        }
        default:
            break;
        }
        const std::uint8_t op = (*pdu)[0];
        // The peer is an ATT client on this link too (a Mac writes its Service Changed setting): its requests
        // get "not supported", its commands nothing. Before, its Write Request was taken for our answer.
        if (att::isPeerRequest(op)) {
            AttBytes refuse{att::kError, op, 0, 0, 0x06};
            if (pdu->size() >= 3) {
                refuse[2] = (*pdu)[1];
                refuse[3] = (*pdu)[2];
            }
            link.send(refuse);
            continue;
        }
        if ((op & 0x40) != 0) {
            continue;
        }
        return pdu;
    }
    return std::nullopt;
}

std::uint16_t exchangeMtu(AttTransport& link, int timeoutMs) {
    AttBytes request{att::kMtuRequest};
    put16(request, att::kWantedMtu);
    if (!link.send(request)) {
        return att::kDefaultMtu;
    }
    const auto reply = answer(link, timeoutMs);
    if (!reply || reply->size() < 3 || (*reply)[0] != att::kMtuResponse) {
        return att::kDefaultMtu;
    }
    return std::clamp<std::uint16_t>(std::min(get16(*reply, 1), att::kWantedMtu), att::kDefaultMtu, att::kWantedMtu);
}

// The value handle of the characteristic with this UUID, from its declaration (type 0x2803).
std::optional<std::uint16_t> valueHandle(AttTransport& link, const Uuid128& characteristic, int timeoutMs) {
    std::uint16_t start = 1;
    while (start != 0) {
        AttBytes request{att::kReadByTypeRequest};
        put16(request, start);
        put16(request, 0xFFFF);
        put16(request, 0x2803);
        if (!link.send(request)) {
            return std::nullopt;
        }
        const auto reply = answer(link, timeoutMs);
        if (!reply || reply->size() < 2 || (*reply)[0] != att::kReadByTypeResponse) {
            return std::nullopt;
        }
        const std::size_t length = (*reply)[1];
        if (length < 7) {
            return std::nullopt;
        }
        std::uint16_t last = 0;
        for (std::size_t at = 2; at + length <= reply->size(); at += length) {
            last = get16(*reply, at);
            if (length == 21 && std::equal(characteristic.begin(), characteristic.end(), reply->begin() + static_cast<long>(at + 5))) {
                return get16(*reply, at + 3);
            }
        }
        if (last == 0 || last == 0xFFFF) {
            return std::nullopt;
        }
        start = static_cast<std::uint16_t>(last + 1);
    }
    return std::nullopt;
}

}

namespace att {

bool isPeerRequest(std::uint8_t op) {
    switch (op) {
    case 0x04: case 0x06: case 0x08: case 0x0A: case 0x0C: case 0x0E: case 0x10: case 0x12: case 0x16: case 0x18: case 0x20:
        return true;
    default:
        return false;
    }
}

std::optional<Uuid128> uuid(const std::string& text) {
    std::string hex;
    for (char c : text) {
        if (c != '-') {
            hex += c;
        }
    }
    if (hex.size() != 32) {
        return std::nullopt;
    }
    Uuid128 out{};
    for (std::size_t index = 0; index < 16; ++index) {
        unsigned value = 0;
        if (std::sscanf(hex.c_str() + index * 2, "%2x", &value) != 1) {
            return std::nullopt;
        }
        out[15 - index] = static_cast<std::uint8_t>(value);
    }
    return out;
}

}

std::optional<AttBytes> attRead(AttTransport& link, const Uuid128& characteristic, int timeoutMs, std::uint16_t* negotiatedMtu) {
    const std::uint16_t mtu = exchangeMtu(link, timeoutMs);
    if (negotiatedMtu) {
        *negotiatedMtu = mtu;
    }
    return attReadValue(link, characteristic, timeoutMs, mtu);
}

std::optional<AttBytes> attReadValue(AttTransport& link, const Uuid128& characteristic, int timeoutMs, std::uint16_t mtu) {
    AttBytes request{att::kReadByTypeRequest};
    put16(request, 1);
    put16(request, 0xFFFF);
    request.insert(request.end(), characteristic.begin(), characteristic.end());
    if (!link.send(request)) {
        return std::nullopt;
    }
    const auto reply = answer(link, timeoutMs);
    if (!reply || reply->size() < 4 || (*reply)[0] != att::kReadByTypeResponse) {
        return std::nullopt;
    }
    const std::size_t length = (*reply)[1];
    if (length < 2 || reply->size() < 2 + length) {
        return std::nullopt;
    }
    const std::uint16_t handle = get16(*reply, 2);
    AttBytes value(reply->begin() + 4, reply->begin() + static_cast<long>(2 + length));
    // A value that filled the answer may go on: read the rest from where it stopped.
    // A Read By Type answer holds at most 253 bytes of value, or MTU - 4.
    if (value.size() < std::min<std::size_t>(mtu - 4, 253)) {
        return value;
    }
    while (value.size() < att::kLongest) {
        AttBytes blob{att::kReadBlobRequest};
        put16(blob, handle);
        put16(blob, static_cast<std::uint16_t>(value.size()));
        if (!link.send(blob)) {
            return std::nullopt;
        }
        const auto part = answer(link, timeoutMs);
        if (!part || part->empty()) {
            return std::nullopt;
        }
        if ((*part)[0] == att::kError) {
            // Not long, or nothing past this offset: the value is whole.
            break;
        }
        if ((*part)[0] != att::kReadBlobResponse) {
            return std::nullopt;
        }
        value.insert(value.end(), part->begin() + 1, part->end());
        if (part->size() - 1 < static_cast<std::size_t>(mtu - 1)) {
            break;
        }
    }
    return value;
}

bool attWrite(AttTransport& link, const Uuid128& characteristic, const AttBytes& value, int timeoutMs,
              std::optional<std::uint16_t> negotiatedMtu) {
    const std::uint16_t mtu = negotiatedMtu ? *negotiatedMtu : exchangeMtu(link, timeoutMs);
    const auto handle = valueHandle(link, characteristic, timeoutMs);
    if (!handle || value.size() > att::kLongest) {
        return false;
    }
    if (value.size() <= static_cast<std::size_t>(mtu - 3)) {
        AttBytes request{att::kWriteRequest};
        put16(request, *handle);
        request.insert(request.end(), value.begin(), value.end());
        const auto reply = link.send(request) ? answer(link, timeoutMs) : std::nullopt;
        return reply && !reply->empty() && (*reply)[0] == att::kWriteResponse;
    }
    const std::size_t piece = static_cast<std::size_t>(mtu - 5);
    for (std::size_t offset = 0; offset < value.size(); offset += piece) {
        AttBytes request{att::kPrepareWriteRequest};
        put16(request, *handle);
        put16(request, static_cast<std::uint16_t>(offset));
        const auto end = std::min(value.size(), offset + piece);
        request.insert(request.end(), value.begin() + static_cast<long>(offset), value.begin() + static_cast<long>(end));
        const auto reply = link.send(request) ? answer(link, timeoutMs) : std::nullopt;
        if (!reply || reply->empty() || (*reply)[0] != att::kPrepareWriteResponse) {
            link.send({att::kExecuteWriteRequest, 0x00});
            return false;
        }
    }
    const auto done = link.send({att::kExecuteWriteRequest, 0x01}) ? answer(link, timeoutMs) : std::nullopt;
    return done && !done->empty() && (*done)[0] == att::kExecuteWriteResponse;
}

LeLink::~LeLink() {
    if (socket_ >= 0) {
        ::close(socket_);
    }
}

bool LeLink::open(const std::string& address, const std::string& addressType, int timeoutMs) {
    if (socket_ >= 0) {
        ::close(socket_);
        socket_ = -1;
    }
    unsigned parts[6];
    if (std::sscanf(address.c_str(), "%x:%x:%x:%x:%x:%x", &parts[0], &parts[1], &parts[2], &parts[3], &parts[4], &parts[5]) != 6) {
        return false;
    }
    socket_ = ::socket(kAfBluetooth, SOCK_SEQPACKET | SOCK_CLOEXEC | SOCK_NONBLOCK, kProtoL2cap);
    if (socket_ < 0) {
        return false;
    }
    L2capAddress local{};
    local.family = kAfBluetooth;
    local.cid = kAttCid;
    local.type = kLePublic;
    if (::bind(socket_, reinterpret_cast<sockaddr*>(&local), sizeof local) < 0) {
        return false;
    }
    L2capAddress remote{};
    remote.family = kAfBluetooth;
    remote.cid = kAttCid;
    remote.type = addressType == "random" ? kLeRandom : kLePublic;
    for (int index = 0; index < 6; ++index) {
        remote.address.bytes[5 - index] = static_cast<std::uint8_t>(parts[index]);
    }
    if (::connect(socket_, reinterpret_cast<sockaddr*>(&remote), sizeof remote) < 0 && errno != EINPROGRESS) {
        return false;
    }
    pollfd waiting{socket_, POLLOUT, 0};
    if (::poll(&waiting, 1, timeoutMs) <= 0) {
        return false;
    }
    int error = 0;
    socklen_t size = sizeof error;
    return ::getsockopt(socket_, SOL_SOCKET, SO_ERROR, &error, &size) == 0 && error == 0;
}

bool LeLink::send(const AttBytes& pdu) {
    return socket_ >= 0 && ::send(socket_, pdu.data(), pdu.size(), MSG_NOSIGNAL) == static_cast<ssize_t>(pdu.size());
}

std::optional<AttBytes> LeLink::receive(int timeoutMs) {
    if (socket_ < 0) {
        return std::nullopt;
    }
    pollfd waiting{socket_, POLLIN, 0};
    if (::poll(&waiting, 1, timeoutMs) <= 0) {
        return std::nullopt;
    }
    AttBytes buffer(att::kWantedMtu + 8);
    const ssize_t size = ::recv(socket_, buffer.data(), buffer.size(), 0);
    if (size <= 0) {
        return std::nullopt;
    }
    buffer.resize(static_cast<std::size_t>(size));
    return buffer;
}

}
