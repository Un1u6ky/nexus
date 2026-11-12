#pragma once

#include <optional>
#include <string>
#include <vector>

namespace nexus {

struct MessageDraft {
    std::vector<std::string> recipients;
    std::string body;
};

// Recipients from a comma, semicolon, or line separated field: phone numbers and email addresses, at most 20.
std::vector<std::string> messageRecipients(const std::string& field);

// The recipients and text from an sms: link, as other apps pass it.
std::optional<MessageDraft> parseSmsLink(const std::string& link);

}
