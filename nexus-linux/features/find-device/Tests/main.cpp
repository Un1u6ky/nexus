#include "Advertisement.hpp"
#include "FindTone.hpp"
#include "LeAtt.hpp"
#include "Presence.hpp"

#include <algorithm>
#include <tuple>
#include <cstdlib>
#include <iostream>
#include <string>

namespace {

int checks = 0;

void expect(bool value, const char* what) {
    ++checks;
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

}


// A Mac as ATT sees it: it sends an indication first, keeps MTU 23, and holds the Nexus service.
class FakePeer : public nexus::AttTransport {
public:
    nexus::AttBytes info;
    nexus::Uuid128 infoUuid{};
    nexus::Uuid128 findUuid{};
    nexus::AttBytes written;
    bool indicated = false;
    bool confirmed = false;
    std::uint16_t mtu = 23;

    bool send(const nexus::AttBytes& pdu) override {
        sent.push_back(pdu);
        const std::uint8_t op = pdu[0];
        if (op == nexus::att::kConfirmation) {
            confirmed = true;
            return true;
        }
        if (!indicated) {
            indicated = true;
            queue.push_back({nexus::att::kIndication, 0x05, 0x00});
            // A Mac is a client on the same link: it writes its Service Changed setting.
            queue.push_back({nexus::att::kWriteRequest, 0x0A, 0x00, 0x02, 0x00});
        }
        if (op == nexus::att::kMtuRequest) {
            queue.push_back({nexus::att::kMtuResponse, static_cast<std::uint8_t>(mtu), 0});
        } else if (op == nexus::att::kReadByTypeRequest && pdu.size() == 21) {
            nexus::AttBytes reply{nexus::att::kReadByTypeResponse, 0, 27, 0};
            const std::size_t room = std::min<std::size_t>(mtu - 4, info.size());
            reply[1] = static_cast<std::uint8_t>(room + 2);
            reply.insert(reply.end(), info.begin(), info.begin() + static_cast<long>(room));
            queue.push_back(reply);
        } else if (op == nexus::att::kReadByTypeRequest) {
            const std::uint16_t start = static_cast<std::uint16_t>(pdu[1] | (pdu[2] << 8));
            if (start > 26) {
                queue.push_back({nexus::att::kError, nexus::att::kReadByTypeRequest, pdu[1], pdu[2], 0x0A});
            } else {
                // Two declarations of 128-bit characteristics: Info at 27, Find at 29.
                nexus::AttBytes reply{nexus::att::kReadByTypeResponse, 21};
                for (auto [declaration, value, uuid] : {std::tuple{26, 27, infoUuid}, std::tuple{28, 29, findUuid}}) {
                    reply.insert(reply.end(), {static_cast<std::uint8_t>(declaration), 0, 0x0A, static_cast<std::uint8_t>(value), 0});
                    reply.insert(reply.end(), uuid.begin(), uuid.end());
                }
                queue.push_back(reply);
                if (start == 1) {
                    secondPage = true;
                }
            }
        } else if (op == nexus::att::kReadBlobRequest) {
            const std::size_t offset = static_cast<std::size_t>(pdu[3] | (pdu[4] << 8));
            nexus::AttBytes reply{nexus::att::kReadBlobResponse};
            const auto end = std::min(info.size(), offset + mtu - 1);
            reply.insert(reply.end(), info.begin() + static_cast<long>(offset), info.begin() + static_cast<long>(end));
            queue.push_back(reply);
        } else if (op == nexus::att::kPrepareWriteRequest) {
            const std::size_t offset = static_cast<std::size_t>(pdu[3] | (pdu[4] << 8));
            pending.resize(std::max(pending.size(), offset + pdu.size() - 5));
            std::copy(pdu.begin() + 5, pdu.end(), pending.begin() + static_cast<long>(offset));
            nexus::AttBytes echo = pdu;
            echo[0] = nexus::att::kPrepareWriteResponse;
            queue.push_back(echo);
        } else if (op == nexus::att::kExecuteWriteRequest) {
            if (pdu[1] == 1) written = pending;
            queue.push_back({nexus::att::kExecuteWriteResponse});
        } else if (op == nexus::att::kWriteRequest) {
            written.assign(pdu.begin() + 3, pdu.end());
            queue.push_back({nexus::att::kWriteResponse});
        }
        return true;
    }
    std::optional<nexus::AttBytes> receive(int) override {
        if (queue.empty()) return std::nullopt;
        auto front = queue.front();
        queue.erase(queue.begin());
        return front;
    }

    std::vector<nexus::AttBytes> sent;
    std::vector<nexus::AttBytes> queue;
    nexus::AttBytes pending;
    bool secondPage = false;
};

int main() {
    nexus::Advertisement ad;
    const auto firstGeneration = ad.generation();
    expect(ad.begin() && ad.registering() && !ad.begin(), "one registration at a time");
    expect(ad.finish(firstGeneration, false) && ad.idle() && ad.begin(), "retry after a busy controller");
    ad.reset();
    expect(ad.begin() && !ad.finish(firstGeneration, true) && ad.registering(), "ignore reply from previous BlueZ");
    expect(ad.finish(ad.generation(), true) && !ad.begin(), "disconnect leaves active advertisement alone");
    ad.reset();
    expect(ad.begin(), "can advertise again after Release");
    expect(nexus::usesShortPresence("android") && nexus::usesShortPresence("windows") &&
           !nexus::usesShortPresence("macos"), "rotate short presence for Android and Windows");
    expect(nexus::needsPresenceAdvertisement("windows", false) &&
           !nexus::needsPresenceAdvertisement("windows", true) &&
           nexus::needsPresenceAdvertisement("android", true) &&
           !nexus::needsPresenceAdvertisement("ios", false), "Windows Link replaces only its own extra advertisement");
    expect(!nexus::searchForWindows("windows", 19999) && nexus::searchForWindows("windows", 20000) &&
           nexus::searchForWindows("windows", 89999) && !nexus::searchForWindows("windows", 90000) &&
           !nexus::searchForWindows("ios", 30000) && !nexus::searchForWindows("macos", 30000) &&
           !nexus::searchForWindows("android", 30000), "extend scans only after a missed Windows refresh");
    expect(nexus::acceptsPresenceWrite("ios") && nexus::acceptsPresenceWrite("macos") &&
           nexus::acceptsPresenceWrite("android") && nexus::acceptsPresenceWrite("windows") &&
           !nexus::acceptsPresenceWrite("linux"),
           "return presence over Link after Info");
    expect(nexus::macLinkQuietMs > 30000 && nexus::macLinkQuietMs + 5000 < 45000,
           "allow Mac link idle timeout and a refresh before presence expires");
    expect(!nexus::needsPhoneLink("macos") && !nexus::needsPhoneLink("windows") &&
           nexus::needsPhoneLink("ios") && nexus::needsPhoneLink("android"), "only phones need Link subscriptions");
    const auto pcm = nexus::findTonePcm();
    expect(pcm.size() == 48000u * 20u, "20 s at 48 kHz");
    expect(pcm[480] != 0, "sound at 10 ms");
    expect(pcm[static_cast<std::size_t>(0.4 * 48000)] == 0, "silence at 0.4 s");
    const auto wav = nexus::findToneWave();
    expect(wav.size() == 44 + pcm.size() * 2, "WAV size");
    expect(wav[0] == 'R' && wav[8] == 'W' && wav[36] == 'd', "RIFF WAVE data header");

    std::array<std::uint8_t, 16> id{};
    for (int index = 0; index < 16; ++index) id[static_cast<std::size_t>(index)] = static_cast<std::uint8_t>(index);
    auto windows = nexus::encodePresence(id, 0x1234, {}, "", 2);
    const auto linked = nexus::windowsLinkPresence(windows);
    expect(linked && linked->id == id && linked->port == 0x1234 && linked->platform == "windows",
           "Windows returns compact presence on Link");
    windows[20] = 1;
    expect(!nexus::windowsLinkPresence(windows), "no addresses on Link");
    windows[20] = 0;
    windows[1] = 3;
    expect(!nexus::windowsLinkPresence(windows) && !nexus::windowsLinkPresence({2, 2}),
           "ignore other platforms and partial writes on Link");
    const auto payload = nexus::encodePresence(id, 0x1234, {{192, 168, 2, 36}, {10, 0, 0, 1}}, "test");
    expect(payload.size() == 21 + 8 + 4, "payload size");
    expect(payload[0] == 2 && payload[1] == 3 && payload[18] == 0x12 && payload[19] == 0x34 && payload[20] == 2, "payload header");
    const auto parsed = nexus::parsePresence(payload);
    const auto brief = nexus::shortPresence(payload);
    const auto broadcast = nexus::parsePresence(brief);
    expect(brief.size() == 21 && broadcast && broadcast->id == id && broadcast->port == 0x1234 &&
           broadcast->name.empty() && broadcast->hosts.empty(), "short presence omits name and addresses");
    expect(nexus::shortPresence({}).empty() && nexus::shortPresence(nexus::encodePresence({}, 0, {}, "")).empty(),
           "do not broadcast an unavailable presence id");
    expect(parsed && parsed->platform == "linux" && parsed->name == "test" && parsed->port == 0x1234, "payload round trip");
    expect(parsed->hosts.size() == 2 && parsed->hosts[0] == "192.168.2.36", "addresses");
    expect(parsed->id == id, "id bytes");

    std::vector<std::uint8_t> legacy = {1};
    legacy.insert(legacy.end(), id.begin(), id.end());
    legacy.push_back('M');
    const auto old = nexus::parsePresence(legacy);
    expect(old && old->platform == "macos" && old->name == "M", "legacy form");
    expect(!nexus::parsePresence({2, 3, 1}), "short payload");

    expect(nexus::publishAddress("enp5s0", {192, 168, 2, 36}), "a LAN address");
    expect(!nexus::publishAddress("docker0", {172, 17, 0, 1}), "docker");
    expect(!nexus::publishAddress("enp5s0", {169, 254, 1, 1}), "link-local");
    expect(nexus::primaryAddress("enp5s0", {192, 168, 2, 36}) && !nexus::primaryAddress("tailscale0", {100, 64, 1, 1}), "primary first");

    expect(nexus::bytesFromHex("00ff10").size() == 3 && nexus::bytesFromHex("00ff10")[1] == 0xff, "hex");

    // Find device from a linked iPhone, in notification pieces.
    nexus::LinkFind link;
    std::vector<std::uint8_t> ring(155);
    for (std::size_t i = 0; i < ring.size(); ++i) {
        ring[i] = static_cast<std::uint8_t>(i);
    }
    std::vector<std::uint8_t> first = {nexus::kLinkFindMark, 0, 2};
    first.insert(first.end(), ring.begin(), ring.begin() + 100);
    std::vector<std::uint8_t> second = {nexus::kLinkFindMark, 1, 2};
    second.insert(second.end(), ring.begin() + 100, ring.end());
    expect(!link.add(first), "half a packet");
    const auto whole = link.add(second);
    expect(whole && *whole == ring, "packet from two pieces");
    std::vector<std::uint8_t> single = {nexus::kLinkFindMark, 0, 1};
    single.insert(single.end(), ring.begin(), ring.end());
    expect(link.add(single) == ring, "packet in one piece");
    expect(!link.add({nexus::kLinkFindMark, 2, 2, 1}) && !link.add({0x00, 0, 1, 1}) && !link.add({nexus::kLinkFindMark, 0, 0, 1}), "bad pieces");
    expect(!link.add(second), "a second piece alone");
    expect(nexus::bytesFromHex("0g").empty(), "bad hex");

    nexus::FindAssembler assembler;
    std::vector<std::uint8_t> part(100, 7);
    std::vector<std::uint8_t> rest(60, 8);
    expect(!assembler.write(0, part), "a part is not whole");
    const auto assembled = assembler.write(100, rest);
    expect(assembled && assembled->size() == 155 && (*assembled)[99] == 7 && (*assembled)[100] == 8, "155 bytes reassembled");
    // NX: an offset past the packet, many device paths, and old pieces are not kept.
    nexus::FindWrites writes;
    expect(!writes.write("/dev_A", 65000, std::vector<std::uint8_t>(10, 1), 0) && writes.size() == 0, "a far offset keeps nothing");
    for (int sender = 0; sender < 50; ++sender) {
        writes.write("/dev_" + std::to_string(sender), 0, std::vector<std::uint8_t>(10, 1), sender);
    }
    expect(writes.size() == nexus::FindWrites::kSenders, "at most eight senders");
    writes.write("/late", 0, std::vector<std::uint8_t>(10, 1), 50 + nexus::FindWrites::kKeepMs);
    expect(writes.size() == 1, "old pieces expire");
    writes.forget("/late");
    expect(writes.size() == 0, "a disconnected sender is forgotten");
    expect(!writes.write("/mac", 0, part, 100), "first piece");
    const auto joined = writes.write("/mac", 100, rest, 101);
    expect(joined && joined->size() == 155 && writes.size() == 0, "whole packet from one sender");
    // Reading and writing the Nexus service over our own LE link (BlueZ's Connect went over classic Bluetooth).
    const auto infoUuid = nexus::att::uuid(nexus::kNearbyInfo);
    const auto findUuid = nexus::att::uuid(nexus::kNearbyFind);
    expect(infoUuid && (*infoUuid)[0] == 0x02 && (*infoUuid)[15] == 0xe7, "the UUID goes little-endian");
    FakePeer mac;
    mac.infoUuid = *infoUuid;
    mac.findUuid = *findUuid;
    for (int index = 0; index < 60; ++index) mac.info.push_back(static_cast<std::uint8_t>(index));
    const auto read = nexus::attRead(mac, *infoUuid, 10);
    expect(read && *read == mac.info, "a 60-byte value is read whole at MTU 23");
    expect(mac.confirmed, "the peer's indication is confirmed");
    expect(std::any_of(mac.sent.begin(), mac.sent.end(), [](const auto& pdu) { return pdu.size() == 5 && pdu[0] == nexus::att::kError && pdu[1] == nexus::att::kWriteRequest && pdu[4] == 0x06; }),
        "the peer's own write request is refused, not taken for our answer");
    FakePeer roomy = mac;
    roomy.sent.clear();
    roomy.queue.clear();
    roomy.indicated = true;
    roomy.mtu = 185;
    std::uint16_t mtu = nexus::att::kDefaultMtu;
    expect(nexus::attRead(roomy, *infoUuid, 10, &mtu) == mac.info, "a short value at a large MTU takes one read");
    expect(std::none_of(roomy.sent.begin(), roomy.sent.end(), [](const auto& pdu) { return pdu[0] == nexus::att::kReadBlobRequest; }), "no blob read when it fits");
    const std::vector<std::uint8_t> ringBytes(155, 0x5A);
    expect(nexus::attWrite(mac, *findUuid, ringBytes, 10) && mac.written == ringBytes, "a 155-byte ring goes in prepared pieces");
    roomy.queue.clear();
    const auto linkUuid = nexus::att::uuid(nexus::kNearbyLink);
    roomy.findUuid = *linkUuid;
    expect(nexus::attWrite(roomy, *linkUuid, payload, 10, mtu) && roomy.written == payload,
        "a presence reply uses the MTU already negotiated for the read");
    expect(std::count_if(roomy.sent.begin(), roomy.sent.end(), [](const auto& pdu) { return pdu[0] == nexus::att::kMtuRequest; }) == 1,
        "reading and replying on one ATT connection exchanges the MTU once");
    nexus::LeLink none;
    expect(!none.open("not an address", "public", 10), "a bad address does not open");
    std::cout << checks << " checks passed\n";
    return 0;
}
