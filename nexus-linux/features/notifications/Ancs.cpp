#include "Ancs.hpp"

#include <algorithm>
#include <cctype>
#include <ctime>

namespace nexus {
namespace {

constexpr std::uint8_t kGetNotificationAttributes = 0;
constexpr std::uint8_t kGetAppAttributes = 1;
constexpr std::uint8_t kPerformNotificationAction = 2;
constexpr std::uint8_t kAsked[] = {kAncsAppIdentifier, kAncsTitle, kAncsSubtitle, kAncsMessage, kAncsDate, kAncsPositiveLabel, kAncsNegativeLabel};

void putUid(std::vector<std::uint8_t>& bytes, std::uint32_t uid) {
    for (int shift = 0; shift < 32; shift += 8) {
        bytes.push_back(static_cast<std::uint8_t>(uid >> shift));
    }
}

std::uint32_t readUid(const std::uint8_t* at) {
    return static_cast<std::uint32_t>(at[0]) | static_cast<std::uint32_t>(at[1]) << 8 | static_cast<std::uint32_t>(at[2]) << 16 | static_cast<std::uint32_t>(at[3]) << 24;
}

bool blank(const std::string& text) {
    return std::all_of(text.begin(), text.end(), [](unsigned char letter) { return std::isspace(letter) != 0; });
}

}

std::optional<AncsEvent> parseAncsEvent(const std::vector<std::uint8_t>& data) {
    if (data.size() < 8 || data[0] > static_cast<std::uint8_t>(AncsEventKind::Removed)) {
        return std::nullopt;
    }
    AncsEvent event;
    event.kind = static_cast<AncsEventKind>(data[0]);
    event.flags = data[1];
    event.category = data[2];
    event.categoryCount = data[3];
    event.uid = readUid(data.data() + 4);
    return event;
}

std::vector<std::uint8_t> ancsGetNotificationAttributes(std::uint32_t uid) {
    std::vector<std::uint8_t> bytes{kGetNotificationAttributes};
    putUid(bytes, uid);
    for (const std::uint8_t attribute : kAsked) {
        bytes.push_back(attribute);
        // Title, Subtitle, and Message carry a two-byte maximum length. The others carry none.
        if (attribute == kAncsTitle || attribute == kAncsSubtitle || attribute == kAncsMessage) {
            const std::uint16_t max = attribute == kAncsTitle ? kAncsTitleLength : attribute == kAncsSubtitle ? kAncsSubtitleLength : kAncsMessageLength;
            bytes.push_back(static_cast<std::uint8_t>(max & 0xFF));
            bytes.push_back(static_cast<std::uint8_t>(max >> 8));
        }
    }
    return bytes;
}

std::vector<std::uint8_t> ancsGetAppAttributes(const std::string& appIdentifier) {
    std::vector<std::uint8_t> bytes{kGetAppAttributes};
    bytes.insert(bytes.end(), appIdentifier.begin(), appIdentifier.end());
    bytes.push_back(0);
    // The display name only.
    bytes.push_back(0);
    return bytes;
}

std::vector<std::uint8_t> ancsPerformAction(std::uint32_t uid, bool positive) {
    std::vector<std::uint8_t> bytes{kPerformNotificationAction};
    putUid(bytes, uid);
    bytes.push_back(positive ? 0 : 1);
    return bytes;
}

std::string AncsResponse::get(std::uint8_t attribute) const {
    const auto found = attributes.find(attribute);
    return found == attributes.end() ? std::string() : found->second;
}

void AncsAssembler::expectNotification() {
    buffer_.clear();
    app_ = false;
    expected_ = std::size(kAsked);
    waiting_ = true;
}

void AncsAssembler::expectApp() {
    buffer_.clear();
    app_ = true;
    expected_ = 1;
    waiting_ = true;
}

void AncsAssembler::reset() {
    buffer_.clear();
    waiting_ = false;
}

std::optional<AncsResponse> AncsAssembler::add(const std::vector<std::uint8_t>& packet) {
    if (!waiting_) {
        return std::nullopt;
    }
    // An answer starts with the command it answers; a stray packet of another one is not ours.
    if (buffer_.empty() && (packet.empty() || packet[0] != (app_ ? kGetAppAttributes : kGetNotificationAttributes))) {
        return std::nullopt;
    }
    buffer_.insert(buffer_.end(), packet.begin(), packet.end());
    auto response = parse();
    if (response) {
        reset();
    }
    return response;
}

std::optional<AncsResponse> AncsAssembler::parse() const {
    const auto& data = buffer_;
    AncsResponse response;
    response.app = app_;
    std::size_t at = 1;
    if (!app_) {
        if (data.size() < 5) {
            return std::nullopt;
        }
        response.uid = readUid(data.data() + 1);
        at = 5;
    } else {
        const auto end = std::find(data.begin() + 1, data.end(), 0);
        if (end == data.end()) {
            return std::nullopt;
        }
        response.appIdentifier.assign(data.begin() + 1, end);
        at = static_cast<std::size_t>(end - data.begin()) + 1;
    }
    while (response.attributes.size() < expected_) {
        if (data.size() < at + 3) {
            return std::nullopt;
        }
        const std::uint8_t id = data[at];
        const std::size_t length = static_cast<std::size_t>(data[at + 1]) | static_cast<std::size_t>(data[at + 2]) << 8;
        if (data.size() < at + 3 + length) {
            return std::nullopt;
        }
        response.attributes[id] = std::string(data.begin() + static_cast<std::ptrdiff_t>(at + 3), data.begin() + static_cast<std::ptrdiff_t>(at + 3 + length));
        at += 3 + length;
    }
    return response;
}

std::optional<std::uint64_t> ancsDate(const std::string& text) {
    if (text.size() != 15 || text[8] != 'T') {
        return std::nullopt;
    }
    for (std::size_t index = 0; index < text.size(); ++index) {
        if (index != 8 && !std::isdigit(static_cast<unsigned char>(text[index]))) {
            return std::nullopt;
        }
    }
    const auto number = [&](std::size_t from, std::size_t count) { return std::stoi(text.substr(from, count)); };
    std::tm local{};
    local.tm_year = number(0, 4) - 1900;
    local.tm_mon = number(4, 2) - 1;
    local.tm_mday = number(6, 2);
    local.tm_hour = number(9, 2);
    local.tm_min = number(11, 2);
    local.tm_sec = number(13, 2);
    local.tm_isdst = -1;
    if (local.tm_mon < 0 || local.tm_mon > 11 || local.tm_mday < 1 || local.tm_mday > 31 || local.tm_hour > 23 || local.tm_min > 59 || local.tm_sec > 60) {
        return std::nullopt;
    }
    const std::time_t seconds = std::mktime(&local);
    if (seconds < 0) {
        return std::nullopt;
    }
    return static_cast<std::uint64_t>(seconds);
}

std::string ancsErrorText(std::uint8_t code) {
    switch (code) {
    case 0xA0: return "The iPhone does not know that command.";
    case 0xA1: return "The iPhone refused the command.";
    case 0xA2: return "The iPhone does not have that notification any more.";
    case 0xA3: return "The iPhone could not do that action.";
    default: return {};
    }
}

std::string ancsAppFallback(const std::string& appIdentifier) {
    if (blank(appIdentifier)) {
        return "iPhone";
    }
    const auto dot = appIdentifier.rfind('.');
    return dot != std::string::npos && dot + 1 < appIdentifier.size() ? appIdentifier.substr(dot + 1) : appIdentifier;
}

bool looksLikeIphone(const std::string& name) {
    std::string lowered = name;
    std::transform(lowered.begin(), lowered.end(), lowered.begin(), [](unsigned char letter) { return letter < 0x80 ? static_cast<char>(std::tolower(letter)) : static_cast<char>(letter); });
    return lowered.find("iphone") != std::string::npos || lowered.find("ipad") != std::string::npos;
}

IphoneNotification iphoneNotification(const AncsEvent& event, const AncsResponse& response, const std::string& app, std::uint64_t now) {
    const std::string appId = response.get(kAncsAppIdentifier);
    IphoneNotification item;
    item.uid = event.uid;
    item.app = blank(app) ? ancsAppFallback(appId) : app;
    item.title = blank(response.get(kAncsTitle)) ? std::string() : response.get(kAncsTitle);
    item.subtitle = blank(response.get(kAncsSubtitle)) ? std::string() : response.get(kAncsSubtitle);
    item.message = blank(response.get(kAncsMessage)) ? std::string() : response.get(kAncsMessage);
    item.time = ancsDate(response.get(kAncsDate)).value_or(now);
    item.call = event.category == kAncsIncomingCall;
    item.missed = event.category == kAncsMissedCall;
    item.silent = event.has(kAncsSilent);
    item.preExisting = event.has(kAncsPreExisting);
    const auto label = [&](std::uint8_t attribute, AncsEventFlag flag, const char* call, const char* other) {
        if (!event.has(flag)) {
            return std::string();
        }
        const std::string text = response.get(attribute);
        return blank(text) ? std::string(item.call ? call : other) : text;
    };
    item.positive = label(kAncsPositiveLabel, kAncsPositiveAction, "Answer", "OK");
    item.negative = label(kAncsNegativeLabel, kAncsNegativeAction, "Decline", "Clear");
    return item;
}

}
