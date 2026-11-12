#include "ContactSearch.hpp"

#include <algorithm>
#include <cctype>
#include <sstream>

namespace nexus {
namespace {

// Lowers ASCII and the Cyrillic letters of UTF-8, enough for names in English and Russian.
std::string lower(const std::string& text) {
    std::string out;
    out.reserve(text.size());
    for (std::size_t index = 0; index < text.size(); ++index) {
        const auto first = static_cast<unsigned char>(text[index]);
        if (first < 0x80) {
            out.push_back(static_cast<char>(std::tolower(first)));
            continue;
        }
        if (first == 0xD0 && index + 1 < text.size()) {
            const auto second = static_cast<unsigned char>(text[index + 1]);
            if (second >= 0x90 && second <= 0x9F) {
                // А..П → а..п
                out.push_back(static_cast<char>(0xD0));
                out.push_back(static_cast<char>(second + 0x20));
                ++index;
                continue;
            }
            if (second >= 0xA0 && second <= 0xAF) {
                // Р..Я → р..я
                out.push_back(static_cast<char>(0xD1));
                out.push_back(static_cast<char>(second - 0x20));
                ++index;
                continue;
            }
            if (second == 0x81) {
                // Ё → ё
                out.push_back(static_cast<char>(0xD1));
                out.push_back(static_cast<char>(0x91));
                ++index;
                continue;
            }
        }
        out.push_back(text[index]);
    }
    return out;
}

bool allDigits(const std::string& word) {
    return !word.empty() && std::all_of(word.begin(), word.end(), [](unsigned char letter) { return std::isdigit(letter); });
}

}

std::vector<Contact> filterContacts(const std::vector<Contact>& items, const std::string& query) {
    std::vector<std::string> words;
    std::istringstream stream(lower(query));
    for (std::string word; stream >> word;) {
        words.push_back(word);
    }
    if (words.empty()) {
        return items;
    }
    std::vector<Contact> found;
    for (const auto& item : items) {
        std::string haystack = item.name + " " + item.org;
        for (const auto& phone : item.phones) haystack += " " + phone.second;
        for (const auto& email : item.emails) haystack += " " + email.second;
        haystack = lower(haystack);
        std::string digits;
        for (const char letter : haystack) {
            if (std::isdigit(static_cast<unsigned char>(letter))) digits.push_back(letter);
        }
        const bool all = std::all_of(words.begin(), words.end(), [&](const std::string& word) {
            return haystack.find(word) != std::string::npos || (allDigits(word) && digits.find(word) != std::string::npos);
        });
        if (all) {
            found.push_back(item);
        }
    }
    return found;
}

std::string contactSummary(const Contact& contact) {
    if (!contact.org.empty()) return contact.org;
    if (!contact.phones.empty()) return contact.phones.front().second;
    if (!contact.emails.empty()) return contact.emails.front().second;
    return {};
}

}
