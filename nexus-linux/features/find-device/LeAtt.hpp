#pragma once

#include <array>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace nexus {

// A small ATT client over Bluetooth LE, for the Nexus service on a Mac, an iPhone, or a phone.
// BlueZ 5.72 connects a device it also knows over classic Bluetooth (a Mac, a paired iPhone) through BR/EDR
// when asked with Device1.Connect, where the Nexus service is not: the read failed with "br-connection-…" and
// such a device never showed BLE on Linux. This talks ATT on an LE link of its own instead.

using AttBytes = std::vector<std::uint8_t>;
using Uuid128 = std::array<std::uint8_t, 16>;

namespace att {

constexpr std::uint8_t kError = 0x01;
constexpr std::uint8_t kMtuRequest = 0x02;
constexpr std::uint8_t kMtuResponse = 0x03;
constexpr std::uint8_t kReadByTypeRequest = 0x08;
constexpr std::uint8_t kReadByTypeResponse = 0x09;
constexpr std::uint8_t kReadBlobRequest = 0x0C;
constexpr std::uint8_t kReadBlobResponse = 0x0D;
constexpr std::uint8_t kWriteRequest = 0x12;
constexpr std::uint8_t kWriteResponse = 0x13;
constexpr std::uint8_t kPrepareWriteRequest = 0x16;
constexpr std::uint8_t kPrepareWriteResponse = 0x17;
constexpr std::uint8_t kExecuteWriteRequest = 0x18;
constexpr std::uint8_t kExecuteWriteResponse = 0x19;
constexpr std::uint8_t kNotification = 0x1B;
constexpr std::uint8_t kIndication = 0x1D;
constexpr std::uint8_t kConfirmation = 0x1E;
constexpr std::uint16_t kDefaultMtu = 23;
constexpr std::uint16_t kWantedMtu = 517;
constexpr std::size_t kLongest = 512;

// A request the peer sends as an ATT client (not a response to ours).
bool isPeerRequest(std::uint8_t op);
// "e7584e58-…" as ATT sends it: little-endian.
std::optional<Uuid128> uuid(const std::string& text);

}

// One ATT PDU out, one in. The LE socket is one; a test gives a scripted peer.
class AttTransport {
public:
    virtual ~AttTransport() = default;
    virtual bool send(const AttBytes& pdu) = 0;
    virtual std::optional<AttBytes> receive(int timeoutMs) = 0;
};

// The whole value of the characteristic with this UUID, read after an MTU exchange.
std::optional<AttBytes> attRead(AttTransport& link, const Uuid128& characteristic, int timeoutMs = 5000,
                                std::uint16_t* negotiatedMtu = nullptr);
std::optional<AttBytes> attReadValue(AttTransport& link, const Uuid128& characteristic, int timeoutMs, std::uint16_t mtu);
// Writes the value with a response; a value longer than the MTU allows goes in prepared pieces.
bool attWrite(AttTransport& link, const Uuid128& characteristic, const AttBytes& value, int timeoutMs = 5000,
              std::optional<std::uint16_t> negotiatedMtu = std::nullopt);

// An LE ATT channel to one device (L2CAP CID 4). `addressType` is BlueZ's "public" or "random".
class LeLink : public AttTransport {
public:
    LeLink() = default;
    ~LeLink() override;
    LeLink(const LeLink&) = delete;
    LeLink& operator=(const LeLink&) = delete;

    bool open(const std::string& address, const std::string& addressType, int timeoutMs = 8000);
    bool send(const AttBytes& pdu) override;
    std::optional<AttBytes> receive(int timeoutMs) override;

private:
    int socket_ = -1;
};

}
