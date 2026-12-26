#include "Ancs.hpp"
#include "NotificationList.hpp"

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
    NotificationList list;
    list.post({"n1", "Pixel", "Messages", "Anna", "Hi", 1});
    list.post({"n2", "Pixel", "Mail", "Report", "Ready", 2});
    expect(list.items().size() == 2 && list.items().front().id == "n2", "the newest is first");
    expect(list.post({"n1", "Pixel", "Messages", "Anna", "Hi again", 3}), "a new message of a chat is new");
    expect(list.items().size() == 3 && list.items().front().body == "Hi again", "each message of a chat stays in the list");
    expect(!list.post({"n1", "Pixel", "Messages", "Anna", "Hi again", 3}) && list.items().size() == 3, "the same message again only updates its entry");
    list.post({"n1", "Galaxy", "Messages", "Bob", "Yo", 4});
    expect(list.items().size() == 4, "the same id from another phone is another notification");
    expect(!list.dismiss("n9", "Pixel"), "an unknown id takes nothing away");
    const auto gone = list.dismiss("n1", "Pixel");
    expect(gone && gone->body == "Hi again" && list.items().size() == 3, "a dismiss takes the one from that phone");
    list.clear();
    list.post({"ancs-3", "iPhone", "Mail", "Report", "One", 1});
    list.post({"ancs-3", "iPhone", "Mail", "Report", "Two", 2});
    expect(list.items().size() == 1 && list.items().front().body == "Two", "an iPhone's notification is one per id, as on the iPhone");
    list.clear();
    list.post({"c1", "Pixel", "Telegram", "Anna", "Hi", 1, "peer-1", true});
    list.post({"c1", "Pixel", "Telegram", "Anna", "And?", 2, "peer-1", true});
    expect(list.items().front().reply && !list.items().back().reply, "only the newest message of a chat can be answered");
    list.forgetReply("c1", "Pixel");
    expect(list.items().size() == 2 && !list.items().front().reply, "a message read on the phone stays and can no longer be answered");
    list.clear();
    for (int index = 0; index < 150; ++index) {
        list.post({"x" + std::to_string(index), "Pixel", "", "t", "", 0});
    }
    expect(list.items().size() == NotificationList::kLimit, "the list stops at 100");
    list.post({"ancs-7", "iPhone", "Mail", "Report", "", 5});
    expect(list.dropPrefix("ancs-") && list.items().size() == NotificationList::kLimit - 1, "the iPhone's go when it reconnects");
    expect(!list.dropPrefix("ancs-"), "nothing more of the iPhone's is left");
    list.clear();
    expect(list.items().empty(), "clear empties it");
    // A message that takes a typed answer keeps the phone it came from, so the answer goes back there.
    list.post({"m1", "Pixel", "Telegram", "Anna", "Hi", 6, "peer-1", true});
    list.post({"m1", "Pixel", "Telegram", "Anna", "Hi?", 7, "peer-1", false});
    expect(list.items().size() == 2 && !list.items().front().reply && list.items().front().peerId == "peer-1", "a newer post of the message says whether it still takes a reply");
    list.clear();

    // The same messages as the Mac and Windows tests.
    expect(oneTimeCode("Your verification code is 482913. Do not share it.") == "482913", "the code after the word is found");
    expect(oneTimeCode("123456 is your Nexus code") == "123456", "the code before the word is found");
    expect(oneTimeCode("Код подтверждения: 4821. Никому его не сообщайте.") == "4821", "a Russian message gives its code");
    expect(oneTimeCode("Покупка 2500 руб. Код: 907 114") == "907114", "a price is skipped and a spaced code is joined");
    expect(oneTimeCode("Пароль 55120 для входа, звонок с +79161234567") == "55120", "a phone number is not a code");
    expect(!oneTimeCode("Оплата 1500 ₽ прошла 10.11.2026 в 12:45"), "a message without the word has no code");
    expect(!oneTimeCode("Your code expires on 2026-11-10"), "a date is not a code");
    expect(!oneTimeCode("Meet at 1830 near the cafe"), "a plain number is not a code");
    // And a few more of Linux's own.
    expect(oneTimeCode("123-456 is your verification code") == "123456", "two groups with a hyphen are one code");
    expect(oneTimeCode("КОД: 7731") == "7731", "the word in capitals");
    expect(!oneTimeCode("Your code: 12"), "two digits are not a code");
    expect(!oneTimeCode("Password changed, you paid 1500.50"), "money is not a code");
    expect(!oneTimeCode("Your code: 4821 USD"), "an amount in dollars is not a code");
    expect(!oneTimeCode("Barcode 482913"), "a word that only ends in code does not name one");
    expect(oneTimeCode("PIN 1234, card 5555 6666") == "1234", "the first number after the word");

    // ANCS, the bytes of Apple's specification.
    const auto added = parseAncsEvent({0, 0x18, 1, 1, 0x2A, 0x01, 0, 0});
    expect(added && added->kind == AncsEventKind::Added && added->category == kAncsIncomingCall && added->uid == 0x12A, "an event is eight bytes");
    expect(added->has(kAncsPositiveAction) && added->has(kAncsNegativeAction) && !added->has(kAncsSilent), "the flags of a call");
    const auto removed = parseAncsEvent({2, 0x04, 4, 0, 7, 0, 0, 0});
    expect(removed && removed->kind == AncsEventKind::Removed && removed->has(kAncsPreExisting), "a removed event");
    expect(!parseAncsEvent({0, 0, 0, 0, 1, 0, 0}), "seven bytes are not an event");
    expect(!parseAncsEvent({3, 0, 0, 0, 1, 0, 0, 0}), "an unknown event kind is turned away");
    expect(ancsGetNotificationAttributes(0x01020304) == std::vector<std::uint8_t>({0, 4, 3, 2, 1, 0, 1, 128, 0, 2, 128, 0, 3, 0, 4, 5, 6, 7}), "title, subtitle, and message carry a maximum length");
    expect(ancsGetAppAttributes("a.b") == std::vector<std::uint8_t>({1, 'a', '.', 'b', 0, 0}), "an app request ends the identifier with a zero");
    expect(ancsPerformAction(9, false) == std::vector<std::uint8_t>({2, 9, 0, 0, 0, 1}) && ancsPerformAction(9, true) == std::vector<std::uint8_t>({2, 9, 0, 0, 0, 0}), "the two actions");

    const auto attribute = [](std::uint8_t id, const std::string& text) {
        std::vector<std::uint8_t> bytes{id, static_cast<std::uint8_t>(text.size() & 0xFF), static_cast<std::uint8_t>(text.size() >> 8)};
        bytes.insert(bytes.end(), text.begin(), text.end());
        return bytes;
    };
    std::vector<std::uint8_t> answer{0, 0x2A, 0x01, 0, 0};
    const std::pair<std::uint8_t, std::string> call[] = {{kAncsAppIdentifier, "com.apple.mobilephone"}, {kAncsTitle, "Anna"}, {kAncsSubtitle, ""}, {kAncsMessage, "Incoming call"}, {kAncsDate, "20261108T143005"}, {kAncsPositiveLabel, ""}, {kAncsNegativeLabel, "Decline"}};
    for (const auto& [id, text] : call) {
        const auto bytes = attribute(id, text);
        answer.insert(answer.end(), bytes.begin(), bytes.end());
    }
    AncsAssembler assembler;
    expect(!assembler.add(answer), "an answer nobody asked for is dropped");
    assembler.expectNotification();
    expect(!assembler.add({1, 'x', 0}), "an answer to another command is not this one");
    // The iPhone cuts the answer wherever the packet ends, also inside a length.
    std::optional<AncsResponse> whole;
    for (std::size_t at = 0; at < answer.size(); at += 20) {
        expect(!whole, "the answer is whole only with its last packet");
        whole = assembler.add(std::vector<std::uint8_t>(answer.begin() + static_cast<std::ptrdiff_t>(at), answer.begin() + static_cast<std::ptrdiff_t>(std::min(answer.size(), at + 20))));
    }
    expect(whole && !whole->app && whole->uid == 0x12A && whole->get(kAncsTitle) == "Anna" && whole->get(kAncsMessage) == "Incoming call", "the pieces make one answer");
    expect(!assembler.waiting(), "a whole answer ends the wait");
    const IphoneNotification ring = iphoneNotification(*added, *whole, "", 99);
    auto missed = *added;
    missed.category = kAncsMissedCall;
    const auto previous = iphoneNotification(missed, *whole, "", 99);
    expect(previous.missed && !previous.call && !ring.missed, "a missed call never rings");
    expect(ring.call && ring.app == "mobilephone" && ring.heading() == "Anna" && ring.body() == "Incoming call", "a call with no app name falls back to the identifier");
    expect(ring.positive == "Answer" && ring.negative == "Decline", "a missing label of a call is Answer");
    expect(ring.time == *ancsDate("20261108T143005") && ring.time != 99, "the iPhone's date is taken");
    assembler.expectApp();
    std::vector<std::uint8_t> named{1, 'a', '.', 'b', 0};
    const auto display = attribute(0, "Phone");
    named.insert(named.end(), display.begin(), display.end());
    const auto app = assembler.add(named);
    expect(app && app->app && app->appIdentifier == "a.b" && app->get(0) == "Phone", "an app answer carries the display name");
    AncsEvent plain;
    plain.flags = kAncsSilent | kAncsNegativeAction;
    AncsResponse bare;
    bare.attributes[kAncsSubtitle] = "Re: plan";
    bare.attributes[kAncsMessage] = "See you";
    const IphoneNotification mail = iphoneNotification(plain, bare, "Mail", 99);
    expect(mail.silent && mail.positive.empty() && mail.negative == "Clear" && mail.heading() == "Mail" && mail.body() == "Re: plan\nSee you" && mail.time == 99, "a plain notification");
    expect(!ancsDate("2026-11-08") && !ancsDate("20261308T143005"), "a date in another shape is not taken");
    expect(ancsErrorText(0xA2) == "The iPhone does not have that notification any more." && ancsErrorText(0x05).empty(), "the Control Point errors");
    expect(looksLikeIphone("iPhone (Anna)") && looksLikeIphone("Anna's iPad") && !looksLikeIphone("Pixel 9"), "an iPhone by its Bluetooth name");
    std::cout << "notifications tests passed\n";
    return 0;
}
