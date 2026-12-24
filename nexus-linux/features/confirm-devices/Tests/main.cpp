#include "TrustSections.hpp"

#include <cstdlib>
#include <iostream>

namespace {

int checks = 0;

void expect(bool value, const char* what) {
    ++checks;
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

nexus::Device device(const std::string& id, const std::string& name, int trust, bool online) {
    nexus::Device row;
    row.id = id;
    row.name = name;
    row.platform = "macos";
    row.trust = trust;
    row.online = online;
    row.lan = true;
    row.capabilities = {"file-transfer"};
    return row;
}

void waitingIsOnlineAndUnknownOnly() {
    const std::vector<nexus::Device> devices = {
        device("b", "zeta", 0, true),
        device("a", "Alpha", 0, true),
        device("c", "gone", 0, false),
        device("d", "friend", 1, true),
        device("self", "me", 0, true),
    };
    const auto sections = nexus::trustSections(devices, {}, "self");
    expect(sections.waiting.size() == 2, "two waiting devices");
    expect(sections.waiting[0].title == "Alpha", "sorted ignoring case");
    expect(sections.waiting[0].caption == "Mac · LAN · Online", "caption like Windows");
    expect(sections.waiting[0].canConfirm, "a device with files can be confirmed");
}

void recordsSplitIntoConfirmedAndBlocked() {
    std::vector<nexus::TrustedRecord> records(3);
    records[0] = {"a", "PC", "windows", "", 1};
    records[1] = {"b", "", "linux", "", 2};
    records[2] = {"c", "Phone", "ios", "", 1};
    const std::vector<nexus::Device> devices = {device("a", "PC", 1, true)};
    const auto sections = nexus::trustSections(devices, records, "self");
    expect(sections.confirmed.size() == 2, "two confirmed");
    expect(sections.confirmed[0].title == "PC" && sections.confirmed[0].caption == "Windows · LAN · Online", "online confirmed");
    expect(sections.confirmed[1].caption == "iPhone · Offline", "offline confirmed");
    expect(sections.blocked.size() == 1 && sections.blocked[0].title == "Blocked device", "blocked fallback name");
    expect(sections.blocked[0].caption == "Linux", "blocked caption is the platform");
}

void anIPadAnnouncesPhoneClient() {
    auto ipad = device("ipad", "Tablet", 0, true);
    ipad.platform = "ios";
    ipad.capabilities = {"file-transfer", "phone-client"};
    const auto sections = nexus::trustSections({ipad}, {}, "self");
    expect(sections.waiting.size() == 1, "the iPad waits for confirmation");
    expect(sections.waiting[0].platform == "ipados", "the iPad uses the iPadOS mark");
    expect(sections.waiting[0].caption == "iPadOS · LAN · Online", "the iPad caption says iPadOS");
    std::vector<nexus::TrustedRecord> records = {{"ipad", "Tablet", "ios", "", 1}};
    auto live = ipad;
    live.trust = 1;
    const auto confirmed = nexus::trustSections({live}, records, "self");
    expect(confirmed.confirmed.size() == 1 && confirmed.confirmed[0].caption == "iPadOS · LAN · Online", "a confirmed iPad keeps iPadOS");
}

}

int main() {
    waitingIsOnlineAndUnknownOnly();
    recordsSplitIntoConfirmedAndBlocked();
    anIPadAnnouncesPhoneClient();
    std::cout << checks << " checks passed\n";
    return 0;
}
