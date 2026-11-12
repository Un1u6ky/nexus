#include "HandoffLink.hpp"

#include <algorithm>
#include <array>
#include <cctype>

namespace nexus {
namespace {

const std::array<const char*, 5> kSchemes = {"http", "https", "mailto", "tel", "sms"};

std::string trim(const std::string& text) {
    std::size_t first = 0;
    std::size_t last = text.size();
    while (first < last && std::isspace(static_cast<unsigned char>(text[first]))) ++first;
    while (last > first && std::isspace(static_cast<unsigned char>(text[last - 1]))) --last;
    return text.substr(first, last - first);
}

std::string lower(std::string text) {
    std::transform(text.begin(), text.end(), text.begin(), [](unsigned char letter) { return static_cast<char>(std::tolower(letter)); });
    return text;
}

bool knownScheme(const std::string& scheme) {
    return std::any_of(kSchemes.begin(), kSchemes.end(), [&](const char* known) { return scheme == known; });
}

}

std::optional<std::string> handoffLink(const std::string& text) {
    const std::string trimmed = trim(text);
    if (trimmed.empty() || trimmed.size() > 8192 || trimmed.find_first_of(" \n\r\t") != std::string::npos) {
        return std::nullopt;
    }
    const std::size_t colon = trimmed.find(':');
    if (colon != std::string::npos && colon > 0) {
        const std::string scheme = lower(trimmed.substr(0, colon));
        const bool schemeLike = std::all_of(scheme.begin(), scheme.end(), [](unsigned char letter) {
            return std::isalnum(letter) || letter == '+' || letter == '-' || letter == '.';
        });
        // "example.com:8080" has letters before the colon too, but then a port follows, not a path.
        const bool port = scheme.find('.') != std::string::npos;
        if (schemeLike && !port) {
            if (!knownScheme(scheme)) {
                return std::nullopt;
            }
            if (scheme == "http" || scheme == "https") {
                const std::string rest = trimmed.substr(colon + 1);
                if (rest.rfind("//", 0) != 0 || rest.size() <= 2) {
                    return std::nullopt;
                }
                return trimmed;
            }
            return trimmed.size() > colon + 1 ? std::optional<std::string>(trimmed) : std::nullopt;
        }
    }
    if (trimmed.find('.') != std::string::npos) {
        const std::string host = trimmed.substr(0, trimmed.find_first_of("/?"));
        const bool plain = std::all_of(host.begin(), host.end(), [](unsigned char letter) {
            return std::isalnum(letter) || letter == '.' || letter == '-' || letter == ':';
        });
        if (plain && host.find('.') != std::string::npos && host.front() != '.' && host.back() != '.') {
            return "https://" + trimmed;
        }
    }
    return std::nullopt;
}

bool handoffOpens(const std::string& url) {
    if (url.empty() || url.size() > 8192) {
        return false;
    }
    if (std::any_of(url.begin(), url.end(), [](unsigned char letter) { return letter < 0x20 || letter == 0x7f; })) {
        return false;
    }
    const std::size_t colon = url.find(':');
    return colon != std::string::npos && knownScheme(lower(url.substr(0, colon)));
}

}
