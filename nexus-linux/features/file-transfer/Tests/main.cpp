#include "ByteFormat.hpp"
#include "DeviceList.hpp"
#include "OfferLine.hpp"

#include <cstdlib>
#include <iostream>

namespace {

int checks = 0;

void expect(bool condition, const char* message) {
    ++checks;
    if (!condition) {
        std::cerr << message << '\n';
        std::exit(1);
    }
}

nexus::Device sample(const std::string& id, const std::string& host) {
    nexus::Device device;
    device.id = id;
    device.name = "Mac";
    device.platform = "macos";
    device.host = host;
    device.port = 1;
    device.trust = 1;
    device.online = true;
    device.lan = true;
    device.capabilities = {"file-transfer"};
    return device;
}

void theSelectedComputerGetsOneAddress() {
    const auto selected = sample("mac", "192.168.1.10");
    const auto other = sample("windows", "192.168.1.20");
    const auto address = nexus::sendTarget({selected, other}, "mac");
    expect(address.has_value(), "the selected computer has an address");
    expect(address->id == "mac", "the send goes to the selected computer");
    expect(address->host == "192.168.1.10" && address->port == 1, "the send uses that computer's address");
    expect(!nexus::sendTarget({selected, other}, "missing").has_value(), "an unknown selection does not send");
}

void aShortGapKeepsTheComputer() {
    std::map<std::string, nexus::HeldDevice> held;
    const auto now = std::int64_t{0};
    const auto first = nexus::keepDevices({sample("mac", "192.168.1.10")}, held, now);
    expect(first.size() == 1, "the computer is listed");
    const auto during = nexus::keepDevices({}, held, now + 5000);
    expect(during.size() == 1 && during[0].id == "mac", "a short gap keeps the computer");
    const auto later = nexus::keepDevices({}, held, now + nexus::kHoldMs);
    expect(later.empty(), "the computer leaves after the hold");
}


void aDeviceListedUnderAnotherIdIsNotHeldTwice() {
    std::map<std::string, nexus::HeldDevice> held;
    const auto now = std::int64_t{0};
    auto session = sample("real-id", "192.168.1.140");
    session.trust = 0;
    auto announced = sample("rotating-id", "192.168.1.140");
    announced.trust = 0;
    nexus::keepDevices({session}, held, now);
    const auto next = nexus::keepDevices({announced}, held, now + 1000);
    expect(next.size() == 1 && next[0].id == "rotating-id", "the same computer under its other id is listed once");
    auto elsewhere = sample("other-mac", "192.168.1.150");
    elsewhere.trust = 0;
    nexus::keepDevices({elsewhere}, held, now + 2000);
    const auto both = nexus::keepDevices({announced}, held, now + 3000);
    expect(both.size() == 2, "a computer with the same name at another address is still held");
}

void anIPadIsShownAsIPadOS() {
    expect(nexus::presentationPlatform("ios", {"file-transfer", "phone-client"}) == "ipados", "an iPad announces phone-client");
    expect(nexus::presentationPlatform("ios", {}, "iPadOS 27.2") == "ipados", "a saved iPadOS system names the iPad");
    expect(nexus::presentationPlatform("ios", {}, "iOS 27.2") == "ios", "an iPhone stays iOS");
    expect(nexus::presentationPlatform("android", {"phone-client"}) == "android-tablet", "an Android tablet announces phone-client");
    expect(nexus::presentationPlatform("android", {"file-transfer"}) == "android", "an Android phone keeps its phone mark");
}

}

void sizesReadTheSameAsTheOtherApps() {
    expect(nexus::formatBytes(999) == "999 B", "bytes below a thousand stay bytes");
    expect(nexus::formatBytes(1500) == "1.5 KB", "a kilobyte is a thousand bytes");
    expect(nexus::formatBytes(129000000) == "129.0 MB", "a megabyte is a million bytes, with a dot");
    expect(nexus::formatBytes(2500000000ULL) == "2.50 GB", "a gigabyte has two decimals");
}

int main() {
    sizesReadTheSameAsTheOtherApps();
    theSelectedComputerGetsOneAddress();
    aShortGapKeepsTheComputer();
    aDeviceListedUnderAnotherIdIsNotHeldTwice();
    anIPadIsShownAsIPadOS();
    // One question at a time; a withdrawn offer leaves the line, the next comes up.
    nexus::OfferLine line;
    expect(line.add({"a", "one.txt", 1}) && line.add({"b", "two.txt", 2}) && line.add({"c", "three.txt", 3}), "three offers");
    expect(!line.add({"a", "one.txt", 1}), "the same offer once");
    expect(line.shown() && line.shown()->id == "a" && line.waiting() == 2, "the first shows, the rest wait");
    expect(!line.drop("b") && line.shown()->id == "a" && !line.holds("b"), "a waiting offer withdrawn leaves quietly");
    expect(line.drop("a") && line.shown() && line.shown()->id == "c", "answering the first shows the next");
    expect(line.drop("c") && !line.shown() && line.waiting() == 0, "the line empties");
    std::cout << checks << " checks passed\n";
    return 0;
}
