#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace nexus {

// A phone's notification: one a trusted Android phone shared over Nexus, or one an iPhone gave
// over Bluetooth (its id then starts with "ancs-").
struct PhoneNotification {
    std::string id;
    std::string peer;
    std::string app;
    std::string title;
    std::string body;
    std::uint64_t time = 0;
    // The Nexus id of the Android phone that shared it; empty for an iPhone's.
    std::string peerId;
    // The phone's app takes a typed answer to it.
    bool reply = false;
};

// The notifications on the page: the newest first, at most 100. An iPhone's (id "ancs-…") is one per id,
// as on the iPhone. An Android phone's chat posts each new message under the same id: each stays in the
// list until Clear, and only the newest can be answered.
class NotificationList {
public:
    static constexpr std::size_t kLimit = 100;

    // A post of an iPhone replaces the one with its id. A post of an Android phone with new text is a new
    // entry; the same text again only updates its entry. True when it is new.
    bool post(PhoneNotification item);
    // An Android phone's notification read or cleared there: its entries stay, and can no longer be answered.
    void forgetReply(const std::string& id, const std::string& peer);
    // The one that was taken away, when it was in the list.
    std::optional<PhoneNotification> dismiss(const std::string& id, const std::string& peer);
    // Takes away every notification whose id starts with `prefix`; true when any went.
    bool dropPrefix(const std::string& prefix);
    void clear();
    const std::vector<PhoneNotification>& items() const { return items_; }

private:
    std::vector<PhoneNotification> items_;
};

// The one-time code in a message, when it carries one: four to eight digits, or two groups of three,
// in a text with a word such as "code" or «код». The same rule as on the Mac and Windows: a date, a
// time, an amount of money, and a phone number are not a code, and the number after the word wins.
std::optional<std::string> oneTimeCode(const std::string& text);

}
