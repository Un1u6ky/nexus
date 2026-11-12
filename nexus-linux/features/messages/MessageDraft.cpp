#include "MessageDraft.hpp"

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

std::vector<std::string> messageRecipients(const std::string& field) {
    std::vector<std::string> out;
    std::string current;
    const auto flush = [&] {
        const std::string item = trim(current);
        current.clear();
        if (item.empty() || out.size() >= 20) {
            return;
        }
        if (item.find('@') != std::string::npos) {
            if (item.size() <= 128) out.push_back(item);
        } else if (const auto number = cleanPhoneNumber(item)) {
            out.push_back(*number);
        }
    };
    for (const char letter : field) {
        if (letter == ',' || letter == ';' || letter == '\n') {
            flush();
        } else {
            current.push_back(letter);
        }
    }
    flush();
    return out;
}

std::optional<MessageDraft> parseSmsLink(const std::string& link) {
    std::string lowered = link.substr(0, 4);
    std::transform(lowered.begin(), lowered.end(), lowered.begin(), [](unsigned char letter) { return static_cast<char>(std::tolower(letter)); });
    if (lowered != "sms:") {
        return std::nullopt;
    }
    std::string raw = link.substr(4);
    while (!raw.empty() && raw.front() == '/') raw.erase(raw.begin());
    const std::size_t question = raw.find('?');
    const std::string people = question == std::string::npos ? raw : raw.substr(0, question);
    MessageDraft draft;
    if (question != std::string::npos) {
        std::string query = raw.substr(question + 1);
        std::size_t start = 0;
        while (start <= query.size()) {
            const std::size_t end = std::min(query.find('&', start), query.size());
            const std::string pair = query.substr(start, end - start);
            const std::size_t equals = pair.find('=');
            if (equals != std::string::npos && equals > 0) {
                std::string key = pair.substr(0, equals);
                std::transform(key.begin(), key.end(), key.begin(), [](unsigned char letter) { return static_cast<char>(std::tolower(letter)); });
                if (key == "body") {
                    std::string value = pair.substr(equals + 1);
                    std::replace(value.begin(), value.end(), '+', ' ');
                    draft.body = unescape(value);
                }
            }
            start = end + 1;
        }
    }
    draft.recipients = messageRecipients(unescape(people));
    if (draft.recipients.empty() && draft.body.empty()) {
        return std::nullopt;
    }
    return draft;
}

}
