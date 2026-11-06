#include "ByteFormat.hpp"
#include "DeviceList.hpp"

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
    std::cout << checks << " checks passed\n";
    return 0;
}
