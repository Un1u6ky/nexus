#include "NotificationList.hpp"

#include <algorithm>
#include <utility>

namespace nexus {
namespace {

// The rule is the one of the Mac and Windows, written out by hand: the feature code has no regular
// expressions with look-behind. The word is
//   \b(code|otp|pin|passcode|password|verification)\b|код|парол|подтвержд
// and the code is
//   (?<![\d.,:/+$€£₽-])(\d{3}[ -]\d{3}|\d{4,8})(?![\d:/-]|[.,]\d|\s?(₽|руб|р\.|rub|usd|eur|\$|€|£))
// both without regard to case.

std::u32string decode(const std::string& text) {
    std::u32string out;
    out.reserve(text.size());
    for (std::size_t index = 0; index < text.size();) {
        const auto lead = static_cast<unsigned char>(text[index]);
        const int extra = lead < 0x80 ? 0 : (lead >> 5) == 0x6 ? 1 : (lead >> 4) == 0xE ? 2 : (lead >> 3) == 0x1E ? 3 : -1;
        if (extra < 0 || index + static_cast<std::size_t>(extra) >= text.size()) {
            out.push_back(0xFFFD);
            ++index;
            continue;
        }
        char32_t point = extra == 0 ? lead : lead & (0x3F >> extra);
        bool whole = true;
        for (int at = 1; at <= extra; ++at) {
            const auto next = static_cast<unsigned char>(text[index + static_cast<std::size_t>(at)]);
            if ((next & 0xC0) != 0x80) {
                whole = false;
                break;
            }
            point = (point << 6) | (next & 0x3F);
        }
        if (!whole) {
            out.push_back(0xFFFD);
            ++index;
            continue;
        }
        out.push_back(point);
        index += static_cast<std::size_t>(extra) + 1;
    }
    return out;
}

// Latin and Russian letters in lower case; the length stays the same, so places stay the same.
std::u32string lowered(std::u32string text) {
    for (auto& letter : text) {
        if (letter >= U'A' && letter <= U'Z') {
            letter += 0x20;
        } else if (letter >= 0x410 && letter <= 0x42F) {
            letter += 0x20;
        } else if (letter == 0x401) {
            letter = 0x451;
        }
    }
    return text;
}

bool digit(char32_t letter) {
    return letter >= U'0' && letter <= U'9';
}

// A letter, a digit, or an underscore: what \b counts as part of a word.
bool wordLetter(char32_t letter) {
    return digit(letter) || (letter >= U'a' && letter <= U'z') || (letter >= U'A' && letter <= U'Z') || letter == U'_'
        || (letter >= 0xC0 && letter <= 0x24F && letter != 0xD7 && letter != 0xF7) || (letter >= 0x370 && letter <= 0x52F);
}

bool space(char32_t letter) {
    return letter == U' ' || (letter >= 0x09 && letter <= 0x0D) || letter == 0x85 || letter == 0xA0 || letter == 0x1680
        || (letter >= 0x2000 && letter <= 0x200A) || letter == 0x2028 || letter == 0x2029 || letter == 0x202F || letter == 0x205F || letter == 0x3000;
}

bool startsWith(const std::u32string& text, std::size_t at, const std::u32string& word) {
    return at <= text.size() && text.compare(at, word.size(), word) == 0;
}

// Where the first word that names a code starts, in a lowered text.
std::optional<std::size_t> hintAt(const std::u32string& text) {
    static const std::u32string whole[] = {U"code", U"otp", U"pin", U"passcode", U"password", U"verification"};
    static const std::u32string part[] = {U"код", U"парол", U"подтвержд"};
    for (std::size_t at = 0; at < text.size(); ++at) {
        for (const auto& word : part) {
            if (startsWith(text, at, word)) {
                return at;
            }
        }
        if (at > 0 && wordLetter(text[at - 1])) {
            continue;
        }
        for (const auto& word : whole) {
            const std::size_t end = at + word.size();
            if (startsWith(text, at, word) && (end >= text.size() || !wordLetter(text[end]))) {
                return at;
            }
        }
    }
    return std::nullopt;
}

// What may not stand right before a code: a digit, a decimal point, a time, a date, a phone number, money.
bool glued(char32_t letter) {
    return digit(letter) || letter == U'.' || letter == U',' || letter == U':' || letter == U'/' || letter == U'+' || letter == U'$'
        || letter == U'€' || letter == U'£' || letter == U'₽' || letter == U'-';
}

bool currencyAt(const std::u32string& text, std::size_t at) {
    static const std::u32string names[] = {U"₽", U"руб", U"р.", U"rub", U"usd", U"eur", U"$", U"€", U"£"};
    for (const auto& name : names) {
        if (startsWith(text, at, name)) {
            return true;
        }
    }
    return false;
}

// True when the code may end before `at`: no digit, time, or date goes on, and no amount of money.
bool endsHere(const std::u32string& text, std::size_t at) {
    if (at >= text.size()) {
        return true;
    }
    const char32_t next = text[at];
    if (digit(next) || next == U':' || next == U'/' || next == U'-') {
        return false;
    }
    if ((next == U'.' || next == U',') && at + 1 < text.size() && digit(text[at + 1])) {
        return false;
    }
    return !currencyAt(text, at) && !(space(next) && currencyAt(text, at + 1));
}

// The length of the code that starts at `at`, 0 when none does.
std::size_t codeAt(const std::u32string& text, std::size_t at) {
    if (!digit(text[at]) || (at > 0 && glued(text[at - 1]))) {
        return 0;
    }
    std::size_t run = at;
    while (run < text.size() && digit(text[run])) {
        ++run;
    }
    const std::size_t length = run - at;
    // Two groups of three: "123 456" or "123-456".
    if (length == 3 && run < text.size() && (text[run] == U' ' || text[run] == U'-')) {
        std::size_t second = run + 1;
        while (second < text.size() && second < run + 4 && digit(text[second])) {
            ++second;
        }
        if (second == run + 4 && endsHere(text, second)) {
            return 7;
        }
    }
    return length >= 4 && length <= 8 && endsHere(text, run) ? length : 0;
}

}

bool NotificationList::post(PhoneNotification item) {
    const bool iphone = item.id.compare(0, 5, "ancs-") == 0;
    const auto before = items_.size();
    items_.erase(std::remove_if(items_.begin(), items_.end(), [&](const PhoneNotification& old) {
        return old.id == item.id && old.peer == item.peer && (iphone || (old.title == item.title && old.body == item.body));
    }), items_.end());
    const bool fresh = items_.size() == before;
    forgetReply(item.id, item.peer);
    items_.insert(items_.begin(), std::move(item));
    if (items_.size() > kLimit) {
        items_.resize(kLimit);
    }
    return fresh;
}

void NotificationList::forgetReply(const std::string& id, const std::string& peer) {
    for (auto& item : items_) {
        if (item.id == id && item.peer == peer) {
            item.reply = false;
        }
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

std::optional<std::string> oneTimeCode(const std::string& utf8) {
    const std::u32string text = lowered(decode(utf8));
    const auto hint = hintAt(text);
    if (!hint) {
        return std::nullopt;
    }
    // "Your code is 123456" and "123456 is your code" are both common. The number after the word wins.
    std::optional<std::pair<std::size_t, std::size_t>> first;
    std::size_t index = 0;
    while (index < text.size()) {
        const auto length = codeAt(text, index);
        if (length == 0) {
            ++index;
            continue;
        }
        if (!first) {
            first = std::make_pair(index, length);
        }
        if (index >= *hint) {
            first = std::make_pair(index, length);
            break;
        }
        index += length;
    }
    if (!first) {
        return std::nullopt;
    }
    std::string digits;
    for (std::size_t at = first->first; at < first->first + first->second; ++at) {
        if (digit(text[at])) {
            digits.push_back(static_cast<char>(text[at]));
        }
    }
    return digits;
}

}
