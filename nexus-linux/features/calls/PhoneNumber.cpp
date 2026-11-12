#include "PhoneNumber.hpp"

#include <algorithm>
#include <cctype>

namespace nexus {
namespace {

std::string trim(const std::string& text) {
    std::size_t first = 0;
    std::size_t last = text.size();
    while (first < last && std::isspace(static_cast<unsigned char>(text[first]))) ++first;
    while (last > first && std::isspace(static_cast<unsigned char>(text[last - 1]))) --last;
    return text.substr(first, last - first);
}

int hex(char letter) {
    if (letter >= '0' && letter <= '9') return letter - '0';
    if (letter >= 'a' && letter <= 'f') return letter - 'a' + 10;
    if (letter >= 'A' && letter <= 'F') return letter - 'A' + 10;
    return -1;
}

std::string unescape(const std::string& text) {
    std::string out;
    for (std::size_t index = 0; index < text.size(); ++index) {
        if (text[index] == '%' && index + 2 < text.size() + 0 && hex(text[index + 1]) >= 0 && hex(text[index + 2]) >= 0) {
            out.push_back(static_cast<char>(hex(text[index + 1]) * 16 + hex(text[index + 2])));
            index += 2;
        } else {
            out.push_back(text[index]);
        }
    }
    return out;
}

}

std::optional<std::string> cleanPhoneNumber(const std::string& text) {
    std::string raw = trim(text);
    std::string lowered = raw;
    std::transform(lowered.begin(), lowered.end(), lowered.begin(), [](unsigned char letter) { return static_cast<char>(std::tolower(letter)); });
    for (const char* prefix : {"tel://", "tel:", "sms://", "sms:"}) {
        const std::string head(prefix);
        if (lowered.rfind(head, 0) == 0) {
            raw = raw.substr(head.size());
            break;
        }
    }
    raw = unescape(raw);
    raw = raw.substr(0, raw.find('?'));
    std::string kept;
    for (const char letter : raw) {
        const auto code = static_cast<unsigned char>(letter);
        if (code < 128 && (std::isdigit(code) || std::string(" +-().*#,;").find(letter) != std::string::npos)) {
            kept.push_back(letter);
        }
    }
    kept = trim(kept);
    const bool anyDigit = std::any_of(kept.begin(), kept.end(), [](unsigned char letter) { return std::isdigit(letter); });
    if (!anyDigit || kept.size() > 64) {
        return std::nullopt;
    }
    return kept;
}

}
