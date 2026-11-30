// The window's sections: the tab each opens on and the device each section's menu shows.
#include "SectionState.hpp"

#include <cstdlib>
#include <iostream>

using namespace nexus;

namespace {

int checks = 0;

void expect(bool value, const char* what) {
    ++checks;
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

}

int main() {
    expect(sectionTabs("share").size() == 3 && sectionTabs("share").front().key == "files", "Share opens with Files");
    expect(sectionTabs("screen").size() == 3 && sectionTabs("screen")[2].key == "pointer", "Screen ends with Pointer");
    expect(sectionTabs("phone").size() == 4 && sectionTabs("phone").back().key == "data", "Phone ends with Phone data");
    expect(sectionTabs("devices").empty() && sectionTabs("settings").empty(), "Devices and Settings have no tabs");

    const std::vector<MenuDevice> listed = {{"mac", false}, {"pixel", true}, {"iphone", true}};
    expect(chooseDevice(listed, "iphone") == "iphone", "the saved device stays");
    expect(chooseDevice(listed, "mac") == "mac", "a saved device that is not online stays chosen");
    expect(chooseDevice(listed, "gone") == "pixel", "a removed device gives way to the first one online");
    expect(chooseDevice(listed, "") == "pixel", "nothing saved: the first one online");
    expect(chooseDevice({{"mac", false}, {"pc", false}}, "") == "mac", "nobody online: the first one");
    expect(chooseDevice({}, "mac").empty(), "no devices: none");

    SectionMemory memory;
    expect(tabOf(memory, "phone") == "notifications", "a section without a saved tab opens on its first");
    memory.tabs["phone"] = "media";
    memory.tabs["share"] = "nonsense";
    expect(tabOf(memory, "phone") == "media", "a section opens on the tab it was left on");
    expect(tabOf(memory, "share") == "files", "an unknown saved tab falls back to the first");
    expect(tabOf(memory, "devices").empty(), "Devices has no tab");

    memory.devices["screen"] = "pc-1";
    memory.devices["phone"] = "";
    memory.data = "calendar";
    const SectionMemory back = readSections(writeSections(memory));
    expect(back.tabs == memory.tabs, "tabs come back");
    expect(back.devices.size() == 1 && back.devices.at("screen") == "pc-1", "devices come back, empty ones are not written");
    expect(back.data == "calendar", "the Phone data tab comes back");
    expect(readSections("data\t\tmovies\n").data == "photos", "an unknown Phone data tab falls back to Photos");
    expect(readSections("junk\ntab\tshare\n\ntab\t\tfiles\r\n").tabs.empty(), "broken lines are skipped");
    expect(readSections("tab\tshare\tclipboard\r\n").tabs.at("share") == "clipboard", "a Windows line end is dropped");

    std::cout << checks << " checks passed\n";
    return 0;
}
