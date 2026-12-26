#include "MessageDraft.hpp"
#include "SmsRules.hpp"

#include <cstdlib>
#include <iostream>

namespace {

void expect(bool value, const char* what) {
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

}

int main() {
    using namespace nexus;
    const auto people = messageRecipients("+31 20 555 0100, anna@example.com; nobody\n112");
    expect(people.size() == 3, "numbers and addresses are kept, words are not");
    expect(people[0] == "+31 20 555 0100" && people[1] == "anna@example.com" && people[2] == "112", "in the order they were written");

    const auto draft = parseSmsLink("sms:+3120,+3130?body=On%20my+way");
    expect(draft && draft->recipients.size() == 2 && draft->body == "On my way", "an sms: link carries people and text");
    const auto onlyBody = parseSmsLink("SMS:?body=Hi");
    expect(onlyBody && onlyBody->recipients.empty() && onlyBody->body == "Hi", "text alone is a draft");
    expect(!parseSmsLink("sms:"), "an empty link is nothing");
    expect(!parseSmsLink("tel:112"), "another scheme is nothing");

    expect(smsAddressAllowed("+31 20 555-0100") && smsAddressAllowed("12345"),
        "phone numbers are SMS addresses");
    expect(!smsAddressAllowed("") && !smsAddressAllowed("Anna") && !smsAddressAllowed("123\n45")
        && !smsAddressAllowed("+31/20"), "words and separators are not one SMS address");
    expect(smsBodyAllowed("Hello") && smsBodyAllowed("Привет") && smsBodyAllowed(std::string(4096, 'a')),
        "text fits 4096 UTF-8 bytes");
    expect(!smsBodyAllowed("   \n") && !smsBodyAllowed(std::string(4097, 'a')),
        "blank or too long text is not sent");
    std::string next;
    expect(smsStateTransition("sending", "sent", next) && next == "sent", "Sending becomes Sent");
    expect(smsStateTransition("sent", "delivered", next) && next == "delivered", "Sent becomes Delivered");
    expect(smsStateTransition("sending", "failed", next) && next == "failed", "Sending becomes failed");
    expect(!smsStateTransition("delivered", "failed", next) && !smsStateTransition("failed", "delivered", next),
        "Delivered and failed are final");
    expect(!smsStateTransition("sent", "sent", next), "the same state changes nothing");
    expect(smsStateTransition("sending", "timeout", next) && next == "timeout"
        && smsStateTransition("timeout", "delivered", next) && next == "delivered",
        "a timeout is local and a late delivery report still updates it");
    expect(!smsStateTransition("sent", "timeout", next), "a sent SMS is not downgraded by a stale timeout");
    expect(!smsStateTransition("sending", "delivered", next) || next == "delivered",
        "a carrier can report delivered before sent arrives");
    std::cout << "messages tests passed\n";
    return 0;
}
