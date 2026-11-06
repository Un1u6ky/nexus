#include "MacKeys.hpp"

#include <map>

namespace nexus::mackeys {
namespace {

// Mac virtual key code → evdev code, the same keys as the Windows table.
const std::map<std::uint16_t, std::uint16_t>& table() {
    static const std::map<std::uint16_t, std::uint16_t> map = {
        {0x00, 30}, {0x01, 31}, {0x02, 32}, {0x03, 33}, {0x04, 35}, {0x05, 34},
        {0x06, 44}, {0x07, 45}, {0x08, 46}, {0x09, 47}, {0x0A, 86}, {0x0B, 48},
        {0x0C, 16}, {0x0D, 17}, {0x0E, 18}, {0x0F, 19}, {0x10, 21}, {0x11, 20},
        {0x12, 2}, {0x13, 3}, {0x14, 4}, {0x15, 5}, {0x16, 7}, {0x17, 6},
        {0x18, 13}, {0x19, 10}, {0x1A, 8}, {0x1B, 12}, {0x1C, 9}, {0x1D, 11},
        {0x1E, 27}, {0x1F, 24}, {0x20, 22}, {0x21, 26}, {0x22, 23}, {0x23, 25},
        {0x24, 28}, {0x25, 38}, {0x26, 36}, {0x27, 40}, {0x28, 37}, {0x29, 39},
        {0x2A, 43}, {0x2B, 51}, {0x2C, 53}, {0x2D, 49}, {0x2E, 50}, {0x2F, 52},
        {0x30, 15}, {0x31, 57}, {0x32, 41}, {0x33, 14}, {0x35, 1},
        {0x37, 125}, {0x36, 126}, {0x38, 42}, {0x3C, 54}, {0x39, 58},
        {0x3A, 56}, {0x3D, 100}, {0x3B, 29}, {0x3E, 97},
        {0x7A, 59}, {0x78, 60}, {0x63, 61}, {0x76, 62}, {0x60, 63}, {0x61, 64},
        {0x62, 65}, {0x64, 66}, {0x65, 67}, {0x6D, 68}, {0x67, 87}, {0x6F, 88},
        {0x69, 183}, {0x6B, 184}, {0x71, 185}, {0x6A, 186}, {0x40, 187}, {0x4F, 188}, {0x50, 189}, {0x5A, 190},
        {0x73, 102}, {0x77, 107}, {0x74, 104}, {0x79, 109}, {0x75, 111}, {0x72, 110},
        {0x7B, 105}, {0x7C, 106}, {0x7D, 108}, {0x7E, 103},
        {0x52, 82}, {0x53, 79}, {0x54, 80}, {0x55, 81}, {0x56, 75}, {0x57, 76},
        {0x58, 77}, {0x59, 71}, {0x5B, 72}, {0x5C, 73},
        {0x41, 83}, {0x43, 55}, {0x45, 78}, {0x4B, 98}, {0x4E, 74}, {0x4C, 96}, {0x51, 117},
        {0x47, 69},
        {0x48, 115}, {0x49, 114}, {0x4A, 113},
    };
    return map;
}

const std::map<std::uint16_t, std::uint16_t>& reverse() {
    static const std::map<std::uint16_t, std::uint16_t> map = [] {
        std::map<std::uint16_t, std::uint16_t> out;
        for (const auto& [mac, evdev] : table()) {
            out.emplace(evdev, mac);
        }
        return out;
    }();
    return map;
}

}

std::optional<std::uint16_t> toEvdev(std::uint16_t mac) {
    const auto found = table().find(mac);
    if (found == table().end()) return std::nullopt;
    return found->second;
}

std::optional<std::uint16_t> fromEvdev(std::uint16_t evdev) {
    const auto found = reverse().find(evdev);
    if (found == reverse().end()) return std::nullopt;
    return found->second;
}

std::uint16_t swapCommandAndControl(std::uint16_t mac) {
    switch (mac) {
    case 0x37: return 0x3B;
    case 0x36: return 0x3E;
    case 0x3B: return 0x37;
    case 0x3E: return 0x36;
    default: return mac;
    }
}

std::uint8_t swapModifiers(std::uint8_t modifiers) {
    std::uint8_t swapped = static_cast<std::uint8_t>(modifiers & ~(kControl | kCommand));
    if (modifiers & kControl) swapped |= kCommand;
    if (modifiers & kCommand) swapped |= kControl;
    return swapped;
}

bool isLanguageSwitch(std::uint16_t evdev, std::uint8_t modifiers) {
    const std::uint8_t relevant = modifiers & 0x0F;
    if (evdev == 57 && relevant == kCommand) {
        return true;
    }
    const bool alt = evdev == 56 || evdev == 100;
    const bool shift = evdev == 42 || evdev == 54;
    return (alt || shift) && relevant == (kShift | kOption);
}

bool isModifier(std::uint16_t evdev) {
    switch (evdev) {
    case 29: case 97: case 42: case 54: case 56: case 100: case 125: case 126: case 58:
        return true;
    default:
        return false;
    }
}

}
