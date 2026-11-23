#include "CaptureFormat.hpp"
#include "HostHandshake.hpp"
#include "MacKeys.hpp"
#include "Packet.hpp"
#include "Seal.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdlib>
#include <iostream>

#include <arpa/inet.h>

namespace {

int checks = 0;

void expect(bool value, const char* what) {
    ++checks;
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

nexus::Bytes pattern(std::size_t size) {
    nexus::Bytes bytes(size);
    for (std::size_t index = 0; index < size; ++index) bytes[index] = static_cast<std::uint8_t>((index * 17) & 0xFF);
    return bytes;
}

std::optional<nexus::AssembledFrame> feed(const std::vector<nexus::DesktopPacket>& packets, const std::vector<int>& drop) {
    nexus::FrameAssembler assembler;
    std::optional<nexus::AssembledFrame> frame;
    for (std::size_t index = 0; index < packets.size(); ++index) {
        bool skip = false;
        for (int lost : drop) skip = skip || static_cast<int>(index) == lost;
        if (skip) continue;
        const auto bytes = packets[index].encode();
        const auto decoded = nexus::DesktopPacket::decode(bytes.data(), bytes.size());
        if (auto done = assembler.ingest(*decoded)) frame = done;
    }
    return frame;
}

}

sockaddr_in at(const char* ip, int port) {
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_port = htons(static_cast<std::uint16_t>(port));
    inet_pton(AF_INET, ip, &address.sin_addr);
    return address;
}

// As it crosses the network: encoded and read back.
nexus::DesktopPacket wire(const nexus::DesktopPacket& packet) {
    const auto bytes = packet.encode();
    return *nexus::DesktopPacket::decode(bytes.data(), bytes.size());
}

// A fake core: a key for each context only for a trusted device.
nexus::DesktopKey coreKey(const nexus::Bytes& context) {
    nexus::DesktopKey key{};
    for (std::size_t index = 0; index < context.size(); ++index) key[index % key.size()] ^= static_cast<std::uint8_t>(context[index] + index * 31 + 9);
    return key;
}

// NX-011, NX-020, NX-036 on Linux: the host's handshake on its own, as DesktopHost runs it.
void hostHandshake() {
    using nexus::HostHandshake;
    const std::string device = "6a1f0c2e-1111-4222-8333-944455556666";
    const std::string rotating = "0b0b0b0b-0000-4000-8000-000000000001";
    bool trusted = true;
    HostHandshake host;
    const HostHandshake::Resolve resolve = [&](const std::string& seen) { return seen == rotating ? device : seen; };
    const HostHandshake::KeyFor keyFor = [&](const std::string& id, const nexus::Bytes& context) -> std::optional<nexus::DesktopKey> {
        if (!trusted || id != device) return std::nullopt;
        return coreKey(context);
    };
    const auto viewer = at("192.168.1.20", 50000);
    const auto attacker = at("192.168.1.66", 50001);

    nexus::DesktopPacket stranger;
    stranger.kind = nexus::DesktopKind::Hello;
    stranger.payload = nexus::helloPayload("0c0c0c0c-0000-4000-8000-000000000002", nexus::handshakeNonce());
    expect(host.hello(wire(stranger), viewer, false, resolve, keyFor, 7, 0).reply == HostHandshake::Reply::Reject, "a stranger's hello is rejected");

    const nexus::Bytes viewerNonce = nexus::handshakeNonce();
    nexus::DesktopPacket hello;
    hello.kind = nexus::DesktopKind::Hello;
    hello.payload = nexus::helloPayload(rotating, viewerNonce);
    const auto challenged = host.hello(wire(hello), viewer, false, resolve, keyFor, 7, 0);
    expect(challenged.reply == HostHandshake::Reply::Challenge && challenged.packet.session == 7 && host.waiting() == 1, "a trusted hello gets a challenge");
    const auto challenge = wire(challenged.packet);
    const auto key = coreKey(nexus::handshakeContext(viewerNonce, challenge.payload));

    nexus::DesktopPacket reply;
    reply.kind = nexus::DesktopKind::Answer;
    reply.session = challenge.session;
    nexus::DesktopKey wrong{};
    wrong.fill(3);
    expect(!host.answer(wire(nexus::protect(reply, wrong)), viewer, 10), "an answer with another key is not taken");
    expect(!host.answer(wire(nexus::protect(reply, key)), attacker, 10), "an answer from another address is not taken");
    const auto proved = host.answer(wire(nexus::protect(reply, key)), viewer, 10);
    expect(proved && proved->id == device && proved->key == key && host.waiting() == 0, "the right answer lets the device in");
    expect(!host.answer(wire(nexus::protect(reply, key)), viewer, 20), "an answer is used once");

    // A recorded hello sent again from elsewhere gets a challenge it cannot answer.
    const auto stolen = host.hello(wire(hello), attacker, false, resolve, keyFor, 8, 30);
    expect(stolen.reply == HostHandshake::Reply::Challenge, "a replayed hello is only challenged");
    nexus::DesktopPacket guess = reply;
    guess.session = stolen.packet.session;
    expect(!host.answer(wire(nexus::protect(guess, key)), attacker, 40), "the old key does not answer a new challenge");

    using nexus::Admission;
    expect(nexus::admit(std::nullopt, viewer, device) == Admission::Admit, "a free screen admits");
    expect(nexus::admit(std::pair(viewer, device), viewer, device) == Admission::Again, "the same viewer moves to its new key");
    expect(nexus::admit(std::pair(viewer, std::string("other")), attacker, device) == Admission::Busy, "another computer holds the screen");
    expect(nexus::fromViewer(std::pair(viewer, 7u), viewer, 7) && !nexus::fromViewer(std::pair(viewer, 7u), attacker, 7)
        && !nexus::fromViewer(std::pair(viewer, 7u), viewer, 8) && !nexus::fromViewer(std::nullopt, viewer, 7), "sealed packets only from the viewer's session");

    // At most 16 open challenges; they expire after 10 seconds; an untrusted device's go at once.
    HostHandshake busy;
    for (int index = 0; index < 20; ++index) busy.hello(wire(hello), at("10.0.0.1", 40000 + index), false, resolve, keyFor, 9, 100);
    expect(busy.waiting() == HostHandshake::kMaxChallenges, "sixteen challenges at most");
    busy.hello(wire(hello), at("10.0.0.2", 1), false, resolve, keyFor, 9, 100 + HostHandshake::kChallengeMs);
    expect(busy.waiting() == 1, "old challenges expire");
    trusted = false;
    busy.keepOnly([&](const std::string& id) { return keyFor(id, nexus::Bytes{1}).has_value(); });
    expect(busy.waiting() == 0, "a device no longer trusted loses its challenge");
    trusted = true;

    // A host that offers a monitor takes only a hello that asks for one, with a size.
    expect(host.hello(wire(hello), viewer, true, resolve, keyFor, 10, 50).reply == HostHandshake::Reply::Reject, "a display host wants a size");
    nexus::DesktopPacket display = hello;
    display.flags = nexus::DesktopPacket::kVirtualDisplay;
    display.width = 5121;
    display.height = 1441;
    expect(host.hello(wire(display), viewer, true, resolve, keyFor, 10, 50).reply == HostHandshake::Reply::Challenge, "a display hello with a size is challenged");
    reply.session = 10;
    const auto displayKey = coreKey(nexus::handshakeContext(viewerNonce, host.hello(wire(display), viewer, true, resolve, keyFor, 10, 51).packet.payload));
    const auto monitor = host.answer(wire(nexus::protect(reply, displayKey)), viewer, 52);
    expect(monitor && monitor->width == 3840 && monitor->height == 1440, "the monitor is even and at most 3840x2160");
}

int main() {
    using nexus::DesktopPacket;
    const auto shard = static_cast<std::size_t>(DesktopPacket::kShardSize);

    const auto payload = pattern(shard * 2 + 40);
    const auto packets = DesktopPacket::protectedVideo(7, 3, 99, 1920, 1080, true, payload);
    expect(packets.size() == 5, "three shards and two parity packets");
    for (const auto& packet : packets) {
        expect(packet.encode().size() + 28 <= 1200, "every sealed packet fits 1200 bytes");
    }
    auto whole = feed(packets, {});
    expect(whole && whole->payload == payload && whole->keyframe && whole->width == 1920, "frame round trip");
    auto one = feed(packets, {1});
    expect(one && one->payload == payload, "one lost shard restored");
    auto last = feed(packets, {2});
    expect(last && last->payload == payload, "the short last shard restored to its length");

    const auto three = pattern(shard * 3 + 10);
    const auto more = DesktopPacket::protectedVideo(7, 4, 0, 10, 10, false, three);
    auto two = feed(more, {0, 2});
    expect(two && two->payload == three, "two lost shards restored");
    auto withoutParity = feed(more, {1, 4});
    expect(withoutParity && withoutParity->payload == three, "restored from the second parity when the first is lost");
    expect(!feed(more, {0, 1, 2}), "three holes cannot be restored");

    nexus::FrameAssembler assembler;
    auto frameA = DesktopPacket::protectedVideo(1, 10, 0, 1, 1, false, pattern(shard * 2));
    auto frameB = DesktopPacket::protectedVideo(1, 11, 0, 1, 1, false, pattern(10));
    assembler.ingest(frameA[0]);
    auto newer = assembler.ingest(frameB[0]);
    expect(assembler.replacedUnfinishedFrame() && newer && newer->id == 11, "a newer frame replaces an unfinished one");
    expect(!assembler.ingest(frameA[1]), "late fragments of an old frame are ignored");

    nexus::DesktopKey key{};
    key[0] = 9;
    DesktopPacket input;
    input.kind = nexus::DesktopKind::Key;
    input.frameId = 5;
    input.payload = {0, 0x31, 1, 0};
    const auto sealed = nexus::protect(input, key);
    expect(sealed.payload.size() == input.payload.size() + 28, "seal overhead 28");
    const auto opened = nexus::reveal(sealed, key);
    expect(opened && opened->payload == input.payload, "seal round trip");
    auto tampered = sealed;
    tampered.frameId = 6;
    expect(!nexus::reveal(tampered, key), "the header is authenticated");
    DesktopPacket hello;
    hello.kind = nexus::DesktopKind::Hello;
    hello.payload = {1, 2, 3};
    expect(nexus::protect(hello, key).payload == hello.payload, "Hello stays clear");

    using namespace nexus::mackeys;
    expect(toEvdev(0x12) == 2 && toEvdev(0x00) == 30 && toEvdev(0x31) == 57, "1, A, Space");
    expect(fromEvdev(29) == 0x3B && fromEvdev(125) == 0x37, "Ctrl and Super");
    expect(swapCommandAndControl(*fromEvdev(29)) == 0x37, "Ctrl goes out as Command");
    expect(swapModifiers(kShift | kCommand | kCaps) == (kShift | kControl | kCaps), "modifier swap");
    expect(isLanguageSwitch(57, kCommand), "Super+Space");
    expect(isLanguageSwitch(56, kShift | kOption), "Shift+Alt");
    expect(!isLanguageSwitch(57, kControl), "Ctrl+Space is not a switch");
    for (int mac = 0; mac < 0x80; ++mac) {
        if (auto evdev = toEvdev(static_cast<std::uint16_t>(mac))) {
            expect(fromEvdev(*evdev).has_value(), "every mapped key maps back");
        }
    }
    expect(nexus::hevcHasKeyframe({0, 0, 0, 1, 0x40, 1, 0, 0, 1, 0x26, 1}), "IDR_W_RADL is a keyframe");
    expect(!nexus::hevcHasKeyframe({0, 0, 0, 1, 0x02, 1}), "a trail picture is not");
    // Over Tailscale no mDNS arrives, so the viewer probes the file-session address.
    {
        const std::string id = "6f9619ff-8b86-d011-b42d-00c04fc964ff";
        std::array<std::uint8_t, 65> key{};
        key.fill(4);
        nexus::DesktopPacket probe;
        probe.kind = nexus::DesktopKind::Probe;
        probe.payload = nexus::probeRequest(id, key.data());
        const nexus::Bytes wire = probe.encode();
        const auto back = nexus::DesktopPacket::decode(wire.data(), wire.size());
        expect(back && back->kind == nexus::DesktopKind::Probe && back->payload.size() == 101, "a probe survives the wire");
        expect(nexus::clearKind(nexus::DesktopKind::Probe) && nexus::clearKind(nexus::DesktopKind::Present), "the probe and its answer are not sealed");
        const auto answer = nexus::probeAnswer(nexus::probeReply("6F9619FF-8B86-D011-B42D-00C04FC964FF", "display"));
        expect(answer && answer->first == id && answer->second == "display", "the answer carries the host id in lower case and the mode");
        expect(nexus::probeAnswer(nexus::probeReply(id, ""))->second.empty(), "a shared screen answers with an empty mode");
        expect(!nexus::probeAnswer(nexus::Bytes{'s', 'h', 'o', 'r', 't'}), "a broken answer is dropped");
        const auto hosts = nexus::probeHosts("192.168.1.10, 100.64.1.8,fe80::1,");
        expect(hosts.size() == 2 && hosts[0] == "192.168.1.10" && hosts[1] == "100.64.1.8", "every IPv4 session address is probed");
        expect(static_cast<int>(nexus::DesktopKind::Probe) == 14 && static_cast<int>(nexus::DesktopKind::Present) == 15, "probe kinds match Mac and Windows");
    }
    {
        // The capture on the graphics card: colour, formats, and the rate GNOME is asked for.
        double y = 0, cb = 0, cr = 0;
        nexus::bt709Limited(1, 1, 1, y, cb, cr);
        expect(std::fabs(y - 235) < 0.01 && std::fabs(cb - 128) < 0.01 && std::fabs(cr - 128) < 0.01, "white is 235, 128, 128");
        nexus::bt709Limited(0, 0, 0, y, cb, cr);
        expect(std::fabs(y - 16) < 0.01 && std::fabs(cb - 128) < 0.01 && std::fabs(cr - 128) < 0.01, "black is 16, 128, 128");
        nexus::bt709Limited(1, 0, 0, y, cb, cr);
        expect(std::lround(y) == 63 && std::lround(cb) == 102 && std::lround(cr) == 240, "red is 63, 102, 240 in BT.709");
        expect(nexus::drmFourcc(8) == 0x34325258u, "SPA BGRx is DRM XRGB8888");
        expect(nexus::drmFourcc(12) == 0x34325241u, "SPA BGRA is DRM ARGB8888");
        expect(nexus::drmFourcc(7) == 0x34324258u && nexus::drmFourcc(11) == 0x34324241u, "SPA RGBx and RGBA are DRM XBGR and ABGR");
        expect(nexus::drmFourcc(2) == 0, "a YUV format has no 32-bit fourcc");
        const auto monitor = nexus::streamRate(60, false);
        expect(monitor.preferred == 120 && monitor.min == 0 && monitor.max == 120, "a monitor is asked for twice the rate");
        const auto display = nexus::streamRate(120, true);
        expect(display.preferred == 120 && display.min == 120 && display.max == 120, "a virtual monitor is asked for exactly its rate, so GNOME makes it 120 Hz");
    }
    // Version 2 handshake: a hello with a rotating id and a nonce, an open challenge, a sealed answer and accept.
    {
        const std::string rotating = "6f9619ff-8b86-d011-b42d-00c04fc964ff";
        const nexus::Bytes nonce = nexus::handshakeNonce();
        expect(nonce.size() == 16 && nonce != nexus::handshakeNonce(), "each hello has a new 16-byte nonce");
        const auto hello = nexus::readHello(nexus::helloPayload(rotating, nonce));
        expect(hello && hello->first == rotating && hello->second == nonce, "a hello carries the rotating id and the nonce");
        nexus::Bytes upper = nexus::helloPayload("6F9619FF-8B86-D011-B42D-00C04FC964FF", nonce);
        expect(nexus::readHello(upper)->first == rotating, "the id is read in lower case");
        nexus::Bytes old = nexus::helloPayload(rotating, nexus::Bytes(65, 4));
        expect(!nexus::readHello(old), "a version 1 hello with a public key is not read");
        const nexus::Bytes host = nexus::handshakeNonce();
        const nexus::Bytes context = nexus::handshakeContext(nonce, host);
        expect(context.size() == 36 && context[0] == 'N' && context[3] == 'D' && std::equal(nonce.begin(), nonce.end(), context.begin() + 4)
            && std::equal(host.begin(), host.end(), context.begin() + 20), "the key context is NXRD, the viewer's nonce, then the host's");
        expect(nexus::clearKind(nexus::DesktopKind::Challenge) && !nexus::clearKind(nexus::DesktopKind::Accept)
            && !nexus::clearKind(nexus::DesktopKind::Answer) && !nexus::clearKind(nexus::DesktopKind::Keepalive), "only the challenge is open; answer, accept, and keepalive are sealed");
        nexus::DesktopKey sessionKey{};
        sessionKey[1] = 3;
        DesktopPacket accept;
        accept.kind = nexus::DesktopKind::Accept;
        accept.session = 42;
        const auto sealedAccept = nexus::protect(accept, sessionKey);
        expect(nexus::reveal(sealedAccept, sessionKey).has_value(), "an empty accept seals and opens");
        nexus::DesktopKey otherKey{};
        expect(!nexus::reveal(sealedAccept, otherKey), "an accept opens only with its session key");
        auto otherSession = sealedAccept;
        otherSession.session = 43;
        expect(!nexus::reveal(otherSession, sessionKey), "the session number is authenticated");
        nexus::Bytes v1 = accept.encode();
        v1[4] = 1;
        expect(!DesktopPacket::decode(v1.data(), v1.size()), "a version 1 packet is dropped");
        for (const auto kind : {nexus::DesktopKind::Challenge, nexus::DesktopKind::Answer, nexus::DesktopKind::Keepalive}) {
            DesktopPacket wire;
            wire.kind = kind;
            wire.session = 7;
            const nexus::Bytes bytes = nexus::protect(wire, sessionKey).encode();
            const auto read = DesktopPacket::decode(bytes.data(), bytes.size());
            expect(read && read->kind == kind && read->session == 7, "the handshake kinds survive the wire");
        }
        nexus::Bytes unknown = accept.encode();
        unknown[5] = 19;
        expect(!DesktopPacket::decode(unknown.data(), unknown.size()), "an unknown kind is dropped");
        expect(static_cast<int>(nexus::DesktopKind::Challenge) == 16 && static_cast<int>(nexus::DesktopKind::Keepalive) == 18, "handshake kinds match Mac and Windows");
    }
    {
        // A sealed click or key recorded on the LAN is refused when sent again, however much later it comes.
        nexus::InputWindow window;
        expect(window.accept(1), "the first input is applied");
        expect(!window.accept(1), "the same input again is refused");
        for (std::uint32_t sequence = 2; sequence <= 200; ++sequence) window.accept(sequence);
        expect(!window.accept(1), "an input older than the window is refused");
        expect(!window.accept(50), "an input from before the last 128 is refused");
        expect(!window.accept(150), "a repeat inside the window is refused");
        expect(window.accept(201), "the next input is applied");
        nexus::InputWindow gaps;
        expect(gaps.accept(10) && gaps.accept(14), "inputs are applied in order");
        expect(gaps.accept(12) && !gaps.accept(12), "an input out of order is applied once");
        nexus::InputWindow wrap;
        expect(wrap.accept(0xFFFFFFFEu) && wrap.accept(3), "the counter wraps");
        expect(!wrap.accept(0xFFFFFFFEu), "a repeat across the wrap is refused");
        wrap.reset();
        expect(wrap.accept(0xFFFFFFFEu), "a new session starts a new window");
    }
    hostHandshake();
    std::cout << checks << " checks passed\n";
    return 0;
}
