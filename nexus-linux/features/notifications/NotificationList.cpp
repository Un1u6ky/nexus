#include "NotificationList.hpp"

#include <algorithm>
#include <cctype>

namespace nexus {
namespace {

std::string lowerAscii(std::string text) {
    std::transform(text.begin(), text.end(), text.begin(), [](unsigned char letter) { return letter < 0x80 ? static_cast<char>(std::tolower(letter)) : static_cast<char>(letter); });
    return text;
}

}

void NotificationList::post(PhoneNotification item) {
    items_.erase(std::remove_if(items_.begin(), items_.end(), [&](const PhoneNotification& old) { return old.id == item.id && old.peer == item.peer; }), items_.end());
    items_.insert(items_.begin(), std::move(item));
    if (items_.size() > kLimit) {
        items_.resize(kLimit);
    }
}

std::optional<PhoneNotification> NotificationList::dismiss(const std::string& id, const std::string& peer) {
    const auto found = std::find_if(items_.begin(), items_.end(), [&](const PhoneNotification& item) { return item.id == id && item.peer == peer; });
    if (found == items_.end()) {
        return std::nullopt;
    }
    PhoneNotification gone = *found;
    items_.erase(found);
    return gone;
}

bool NotificationList::dropPrefix(const std::string& prefix) {
    const auto before = items_.size();
    items_.erase(std::remove_if(items_.begin(), items_.end(), [&](const PhoneNotification& item) { return item.id.compare(0, prefix.size(), prefix) == 0; }), items_.end());
    return items_.size() != before;
}

void NotificationList::clear() {
    items_.clear();
}

std::optional<std::string> oneTimeCode(const std::string& text) {
    const std::string lowered = lowerAscii(text);
    // "код", "Код", "пароль", "Пароль" in UTF-8, next to the English words.
    const char* words[] = {"code", "otp", "passcode", "password", "pin", "verification", "\xD0\xBA\xD0\xBE\xD0\xB4", "\xD0\x9A\xD0\xBE\xD0\xB4", "\xD0\xBF\xD0\xB0\xD1\x80\xD0\xBE\xD0\xBB", "\xD0\x9F\xD0\xB0\xD1\x80\xD0\xBE\xD0\xBB"};
    const bool named = std::any_of(std::begin(words), std::end(words), [&](const char* word) { return lowered.find(word) != std::string::npos; });
    if (!named) {
        return std::nullopt;
    }
    std::size_t index = 0;
    while (index < text.size()) {
        if (!std::isdigit(static_cast<unsigned char>(text[index]))) {
            ++index;
            continue;
        }
        std::size_t end = index;
        std::string digits;
        // A code may be written in two groups: "123 456" or "123-456".
        while (end < text.size()) {
            const char letter = text[end];
            if (std::isdigit(static_cast<unsigned char>(letter))) {
                digits.push_back(letter);
                ++end;
            } else if ((letter == ' ' || letter == '-') && digits.size() == 3 && end + 3 < text.size() + 1
                && std::isdigit(static_cast<unsigned char>(text[end + 1]))
                && (end + 4 >= text.size() || !std::isdigit(static_cast<unsigned char>(text[end + 4])))
                && end + 3 < text.size() && std::isdigit(static_cast<unsigned char>(text[end + 2])) && std::isdigit(static_cast<unsigned char>(text[end + 3]))) {
                ++end;
            } else {
                break;
            }
        }
        const bool money = end < text.size() && (text[end] == '.' || text[end] == ',') && end + 1 < text.size() && std::isdigit(static_cast<unsigned char>(text[end + 1]));
        const bool glued = index > 0 && (std::isalpha(static_cast<unsigned char>(text[index - 1])) || text[index - 1] == '+' || text[index - 1] == '.' || text[index - 1] == ',');
        if (digits.size() >= 4 && digits.size() <= 8 && !money && !glued) {
            return digits;
        }
        index = std::max(end, index + 1);
    }
    return std::nullopt;
}

}
