#include "PointerWire.hpp"

#include "MacKeys.hpp"

#include <openssl/rand.h>

#include <algorithm>
#include <chrono>
#include <cstring>

namespace nexus {

Bytes encodeAnnouncement(const DeviceId& id, int width, int height, const Bytes& nonce) {
    Bytes out(kAnnouncementSize, 0);
    out[0] = 'N';
    out[1] = 'X';
    out[2] = 'S';
    out[3] = 'K';
    out[4] = kPointerVersion;
    out[5] = static_cast<std::uint8_t>(width >> 8);
    out[6] = static_cast<std::uint8_t>(width);
    out[7] = static_cast<std::uint8_t>(height >> 8);
    out[8] = static_cast<std::uint8_t>(height);
    std::copy(id.begin(), id.end(), out.begin() + 9);
    std::copy_n(nonce.begin(), std::min(nonce.size(), kPointerNonce), out.begin() + 25);
    return out;
}

std::optional<Announcement> readAnnouncement(const std::uint8_t* data, std::size_t size) {
    if (size != kAnnouncementSize || data[0] != 'N' || data[1] != 'X' || data[2] != 'S' || data[3] != 'K' || data[4] != kPointerVersion) {
        return std::nullopt;
    }
    Announcement announcement;
    announcement.width = (data[5] << 8) | data[6];
    announcement.height = (data[7] << 8) | data[8];
    std::copy(data + 9, data + 25, announcement.id.begin());
    announcement.nonce.assign(data + 25, data + kAnnouncementSize);
    return announcement;
}

Bytes pointerContext(const Bytes& nonce) {
    Bytes context = {'N', 'X', 'S', 'E'};
    context.insert(context.end(), nonce.begin(), nonce.end());
    return context;
}

Bytes pointerNonce() {
    Bytes nonce(kPointerNonce);
    RAND_bytes(nonce.data(), static_cast<int>(nonce.size()));
    return nonce;
}

Bytes sealPointer(const DesktopKey& key, std::uint64_t counter, const Bytes& packet) {
    const Bytes mark = {'N', 'X', 'S', 'E'};
    Bytes plain(8 + 40, 0);
    for (int index = 0; index < 8; ++index) {
        plain[index] = static_cast<std::uint8_t>(counter >> (56 - 8 * index));
    }
    std::copy_n(packet.begin(), std::min<std::size_t>(packet.size(), 40), plain.begin() + 8);
    Bytes sealed = sealBytes(key, mark, plain);
    sealed.insert(sealed.begin(), mark.begin(), mark.end());
    return sealed;
}

std::optional<OpenedPointer> openPointer(const DesktopKey& key, const std::uint8_t* data, std::size_t size) {
    if (size != kSealedPointer || std::memcmp(data, "NXSE", 4) != 0) {
        return std::nullopt;
    }
    const Bytes mark = {'N', 'X', 'S', 'E'};
    const auto plain = openBytes(key, mark, Bytes(data + 4, data + size));
    if (!plain || plain->size() != 48) {
        return std::nullopt;
    }
    OpenedPointer opened;
    for (int index = 0; index < 8; ++index) {
        opened.counter = (opened.counter << 8) | (*plain)[index];
    }
    opened.packet.assign(plain->begin() + 8, plain->end());
    return opened;
}

std::uint64_t PointerCounter::next(std::uint64_t nowMicros) {
    last_ = std::max(nowMicros, last_ + 1);
    return last_;
}

std::uint64_t PointerCounter::next() {
    const auto micros = std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::system_clock::now().time_since_epoch()).count();
    return next(static_cast<std::uint64_t>(std::max<std::int64_t>(0, micros)));
}

bool PointerReplay::fresh(const std::string& id, std::uint64_t counter) {
    const auto found = last_.find(id);
    if (found != last_.end() && counter <= found->second) {
        return false;
    }
    last_[id] = counter;
    return true;
}

int wheelToWire(int linuxValue120, bool naturalPeer) {
    const int wire = -linuxValue120;
    return naturalPeer ? -wire : wire;
}

void KeyInjector::sync(std::uint8_t modifiers) {
    const std::pair<std::uint8_t, int> pairs[] = {{mackeys::kShift, 42}, {mackeys::kControl, 29}, {mackeys::kOption, 56}, {mackeys::kCommand, 125}};
    for (const auto& [bit, code] : pairs) {
        const bool want = (modifiers & bit) != 0;
        const bool have = held_.count(code) != 0;
        if (want && !have) {
            press_(code, true);
            held_.insert(code);
        } else if (!want && have) {
            press_(code, false);
            held_.erase(code);
        }
    }
}

void KeyInjector::key(std::uint16_t mac, bool down, std::uint8_t modifiers) {
    if (mac == mackeys::kLanguage) {
        // The Mac Globe key: GNOME switches the input source with Super+Space.
        if (down) {
            sync(0);
            press_(125, true);
            press_(57, true);
            press_(57, false);
            press_(125, false);
        }
        return;
    }
    const auto evdev = mackeys::toEvdev(mackeys::swapCommandAndControl(mac));
    if (!evdev) {
        return;
    }
    if (mackeys::isModifier(*evdev)) {
        press_(*evdev, down);
        if (down) held_.insert(*evdev); else held_.erase(*evdev);
        return;
    }
    if (down) {
        sync(mackeys::swapModifiers(modifiers));
        held_.insert(*evdev);
    } else {
        held_.erase(*evdev);
    }
    press_(*evdev, down);
}

void KeyInjector::releaseAll() {
    for (int code : held_) {
        press_(code, false);
    }
    held_.clear();
}

std::uint8_t KeyReader::modifiers() const {
    std::uint8_t mask = 0;
    if (down_.count(42) || down_.count(54)) mask |= mackeys::kShift;
    if (down_.count(29) || down_.count(97)) mask |= mackeys::kControl;
    if (down_.count(56) || down_.count(100)) mask |= mackeys::kOption;
    if (down_.count(125) || down_.count(126)) mask |= mackeys::kCommand;
    if (down_.count(58)) mask |= mackeys::kCaps;
    return mask;
}

std::vector<KeyReader::WireKey> KeyReader::key(int evdev, bool down) {
    std::vector<WireKey> out;
    const std::uint8_t before = modifiers();
    if (down) down_.insert(evdev); else down_.erase(evdev);
    if (down && mackeys::isLanguageSwitch(static_cast<std::uint16_t>(evdev), before)) {
        out.push_back({mackeys::kLanguage, true, 0});
        out.push_back({mackeys::kLanguage, false, 0});
        swallow_ = true;
        return out;
    }
    if (swallow_) {
        if (!down && modifiers() == 0) swallow_ = false;
        if (!down) return out;
        swallow_ = false;
    }
    const auto mac = mackeys::fromEvdev(static_cast<std::uint16_t>(evdev));
    if (!mac) {
        return out;
    }
    out.push_back({mackeys::swapCommandAndControl(*mac), down, mackeys::swapModifiers(modifiers())});
    return out;
}

std::vector<KeyReader::WireKey> KeyReader::releaseAll() {
    std::vector<WireKey> out;
    for (int evdev : std::set<int>(down_)) {
        if (const auto mac = mackeys::fromEvdev(static_cast<std::uint16_t>(evdev))) {
            out.push_back({mackeys::swapCommandAndControl(*mac), false, 0});
        }
    }
    down_.clear();
    swallow_ = false;
    return out;
}

}
