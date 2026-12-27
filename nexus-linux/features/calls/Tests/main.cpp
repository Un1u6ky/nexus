#include "CallRules.hpp"
#include "HeadsetRules.hpp"
#include "PhoneNumber.hpp"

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
    using nexus::cleanPhoneNumber;
    expect(cleanPhoneNumber("+31 (20) 555-0100") == "+31 (20) 555-0100", "a written number stays");
    expect(cleanPhoneNumber("tel:+31205550100") == "+31205550100", "the tel: prefix goes");
    expect(cleanPhoneNumber("TEL://112") == "112", "the prefix is compared without case");
    expect(cleanPhoneNumber("sms:+3120?body=hi") == "+3120", "the query goes");
    expect(cleanPhoneNumber("tel:%2B31%2020") == "+31 20", "percent escapes are read");
    expect(cleanPhoneNumber("call 555 now") == "555", "letters go");
    expect(!cleanPhoneNumber("abc"), "no digit, no number");
    expect(!cleanPhoneNumber(""), "nothing is no number");
    expect(!cleanPhoneNumber(std::string(70, '1')), "longer than 64 is refused");

    using namespace nexus;
    const std::vector<std::string> ring = {"answer", "decline"};
    expect(callStateValid("ringing") && callStateValid("held") && !callStateValid("unknown"), "known call states only");
    expect(callActionAvailable("ringing", ring, "answer"), "a ringing call can be answered when the phone offers it");
    expect(callActionAvailable("ringing", ring, "decline"), "a ringing call can be declined when the phone offers it");
    expect(!callActionAvailable("ringing", ring, "end") && !callActionAvailable("ringing", ring, "mute")
        && !callActionAvailable("ringing", ring, "hold") && !callActionAvailable("ringing", ring, "keypad"),
        "a ringing call offers no active-call controls");
    expect(!callActionAvailable("ringing", {"decline"}, "answer"), "an action the phone did not list is not shown");
    const std::vector<std::string> active = {"end", "hold", "mute", "keypad"};
    expect(callActionAvailable("active", active, "end") && callActionAvailable("active", active, "hold")
        && callActionAvailable("active", active, "mute") && callActionAvailable("active", active, "keypad"),
        "an active call offers its listed controls");
    expect(!callActionAvailable("active", active, "answer") && !callActionAvailable("active", active, "resume")
        && !callActionAvailable("active", active, "decline"),
        "an active call cannot be answered, declined, or resumed");
    expect(callActionAvailable("held", {"end", "resume", "mute", "keypad"}, "resume")
        && !callActionAvailable("held", {"end", "resume", "mute", "keypad"}, "hold"),
        "a held call resumes but cannot be put on hold again");
    expect(callActionAvailable("dialing", {"end"}, "end") && !callActionAvailable("dialing", {"end"}, "keypad"),
        "a dialing call can only end");
    expect(callCommandValid("keypad", "*", true) && callCommandValid("keypad", "A", true)
        && !callCommandValid("keypad", "**", true) && !callCommandValid("keypad", "x", true)
        && !callCommandValid("keypad", "", false), "keypad sends one DTMF character");
    expect(callCommandValid("mute", "true", true) && callCommandValid("mute", "false", true)
        && !callCommandValid("mute", "yes", true) && !callCommandValid("mute", "", false),
        "mute carries true or false");
    expect(callCommandValid("answer", "", false) && !callCommandValid("answer", "1", true),
        "answer takes no value");

    expect(headsetCallState("active") == "active" && headsetCallState("held") == "held"
        && headsetCallState("incoming") == "incoming" && headsetCallState("waiting") == "incoming"
        && headsetCallState("dialing") == "outgoing" && headsetCallState("alerting") == "outgoing"
        && headsetCallState("disconnected") == "idle" && headsetCallState("weird") == "idle",
        "Telephony call states map to Nexus call states");
    expect(headsetCallIndex({}) == std::vector<std::string>{}.size(), "no calls, no visible call");
    expect(headsetCallIndex({"incoming"}) == 0, "an incoming call is visible");
    expect(headsetCallIndex({"disconnected", "held"}) == 1, "a held call is visible");
    expect(headsetCallIndex({"incoming", "active", "dialing"}) == 1, "the active call wins");
    expect(headsetCallIndex({"held", "incoming"}) == 0, "a held call wins over incoming");
    expect(headsetCallIndex({"alerting", "dialing"}) == 1, "dialing wins over alerting");
    expect(headsetNeedsAudio("active") && !headsetNeedsAudio("incoming") && !headsetNeedsAudio("held"),
        "only an active call needs computer audio");
    {
        const HeadsetCall incoming = headsetCallView("incoming", "Anna");
        expect(incoming.state == "ringing" && incoming.direction == "incoming" && incoming.name == "Anna"
            && incoming.number.empty() && incoming.actions == std::vector<std::string>{"answer", "decline"},
            "an incoming headset call rings with answer and decline");
        const HeadsetCall named = headsetCallView("incoming", "Anna", "+31 20 555 0100");
        expect(named.name == "Anna" && named.number == "+31 20 555 0100",
            "a named caller keeps the shown name and number");
        const HeadsetCall numberOnly = headsetCallView("incoming", "112", "112");
        expect(numberOnly.name.empty() && numberOnly.number == "112",
            "a number is not repeated as the caller name");
        const HeadsetCall active = headsetCallView("active", "+31 20 555 0100");
        expect(active.state == "active" && active.number == "+31 20 555 0100" && active.name.empty()
            && active.actions == std::vector<std::string>{"end", "keypad"},
            "an active headset call shows its number, end, and keypad");
        const HeadsetCall outgoing = headsetCallView("outgoing", "112");
        expect(outgoing.state == "dialing" && outgoing.direction == "outgoing" && outgoing.number == "112"
            && outgoing.actions == std::vector<std::string>{"end"}, "an outgoing headset call dials");
        const HeadsetCall held = headsetCallView("held", "");
        expect(held.state == "held" && held.actions == std::vector<std::string>{"end"},
            "a held headset call can be ended");
        const HeadsetCall idle = headsetCallView("idle", "Anna");
        expect(idle.state.empty() && idle.actions.empty(), "an idle headset has no call window");
    }

    std::cout << "calls tests passed\n";
    return 0;
}
