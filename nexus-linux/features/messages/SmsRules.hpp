#pragma once

#include <string>

namespace nexus {

// A phone number an SMS can be sent to through the phone: at least one ASCII digit, at most
// 64 bytes, and only digits or " +-().*#,;", as the NXS1 messages/send schema checks.
bool smsAddressAllowed(const std::string& address);

// The message body is not blank and is at most 4096 UTF-8 bytes.
bool smsBodyAllowed(const std::string& body);

// The states an SMS sent from Nexus or read from the phone can show. `timeout` is local:
// the phone did not answer a request, so it is not known whether the SMS was sent.
bool smsStateKnown(const std::string& state);
bool smsStateFinal(const std::string& state);

// Moves a local outgoing SMS from `current` to `incoming`. Delivered and failed are final;
// sent never goes back to sending; timeout only replaces sending, and a late phone report
// still updates a timeout. Returns false and leaves `next` empty when the report is stale.
bool smsStateTransition(const std::string& current, const std::string& incoming, std::string& next);

}
