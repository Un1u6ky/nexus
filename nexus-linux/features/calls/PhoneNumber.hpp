#pragma once

#include <optional>
#include <string>

namespace nexus {

// Keeps the characters a phone dialer understands (digits and + - ( ) . * # , ; and spaces), or
// nothing when no digit is left. A tel: or sms: prefix and a query are dropped. The same rule as
// CallDial.Clean on Windows and Calls.clean on Android, and as the core's schema.
std::optional<std::string> cleanPhoneNumber(const std::string& text);

}
