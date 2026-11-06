#pragma once

#include <cstdint>
#include <optional>

namespace nexus {

// Key codes on the wire are Mac virtual key codes, for every computer. Linux works with
// evdev codes (linux/input-event-codes.h); X11 key codes are evdev + 8.
namespace mackeys {

inline constexpr std::uint8_t kShift = 1;
inline constexpr std::uint8_t kControl = 2;
inline constexpr std::uint8_t kOption = 4;
inline constexpr std::uint8_t kCommand = 8;
inline constexpr std::uint8_t kCaps = 16;
inline constexpr std::uint16_t kLanguage = 0x3F;

std::optional<std::uint16_t> toEvdev(std::uint16_t mac);
std::optional<std::uint16_t> fromEvdev(std::uint16_t evdev);

// Copy is Command on a Mac and Control on Linux and Windows. Linux swaps them once on the
// way out and once on the way in, like Windows, so Ctrl on Linux arrives as Command on a Mac.
std::uint16_t swapCommandAndControl(std::uint16_t mac);
std::uint8_t swapModifiers(std::uint8_t modifiers);

// Super+Space or Shift+Alt, the usual layout switches on Linux, become the Mac Globe key.
// evdev is the key that went down; modifiers are Mac bits before any swap (Super = Command).
bool isLanguageSwitch(std::uint16_t evdev, std::uint8_t modifiers);
bool isModifier(std::uint16_t evdev);

}
}
