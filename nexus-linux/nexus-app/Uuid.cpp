#include "Uuid.hpp"

#include <cstdio>
#include <string>

namespace nexus {
namespace {

int hexValue(char letter) {
    if (letter >= '0' && letter <= '9') {
        return letter - '0';
    }
    if (letter >= 'a' && letter <= 'f') {
        return letter - 'a' + 10;
    }
    if (letter >= 'A' && letter <= 'F') {
        return letter - 'A' + 10;
    }
    return -1;
}

}

std::string formatUuid(const std::uint8_t bytes[16]) {
    char text[37];
    std::snprintf(
        text,
        sizeof(text),
        "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
        bytes[0],
        bytes[1],
        bytes[2],
        bytes[3],
        bytes[4],
        bytes[5],
        bytes[6],
        bytes[7],
        bytes[8],
        bytes[9],
        bytes[10],
        bytes[11],
        bytes[12],
        bytes[13],
        bytes[14],
        bytes[15]);
    return text;
}

bool parseUuid(const std::string& text, std::uint8_t out[16]) {
    std::string hex;
    hex.reserve(32);
    for (const char letter : text) {
        if (letter == '-') {
            continue;
        }
        if (hexValue(letter) < 0) {
            return false;
        }
        hex.push_back(letter);
    }
    if (hex.size() != 32) {
        return false;
    }
    for (int index = 0; index < 16; ++index) {
        const int high = hexValue(hex[index * 2]);
        const int low = hexValue(hex[index * 2 + 1]);
        out[index] = static_cast<std::uint8_t>((high << 4) | low);
    }
    return true;
}

}
