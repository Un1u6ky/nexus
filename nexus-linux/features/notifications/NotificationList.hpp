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
};

// The notifications on the page: the newest first, at most 100, one per id and phone.
class NotificationList {
public:
    static constexpr std::size_t kLimit = 100;

    // A post replaces an older one with the same id from the same phone.
    void post(PhoneNotification item);
    // The one that was taken away, when it was in the list.
    std::optional<PhoneNotification> dismiss(const std::string& id, const std::string& peer);
    // Takes away every notification whose id starts with `prefix`; true when any went.
    bool dropPrefix(const std::string& prefix);
    void clear();
    const std::vector<PhoneNotification>& items() const { return items_; }

private:
    std::vector<PhoneNotification> items_;
};

// The one-time code in a message, when it carries one: four to eight digits next to a word such as
// "code" or «код». A year or an amount of money on its own is not a code.
std::optional<std::string> oneTimeCode(const std::string& text);

}
