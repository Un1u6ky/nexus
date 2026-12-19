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
    expect(sectionTabs("phone").size() == 3 && sectionTabs("phone").back().key == "data", "Phone ends with Phone data");
    expect(sectionTabs("media").size() == 3 && sectionTabs("media")[0].key == "sound"
        && sectionTabs("media")[1].key == "camera" && sectionTabs("media")[2].key == "microphone", "Media has Sound, Camera, Microphone");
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
    memory.tabs["media"] = "camera";
    memory.tabs["share"] = "nonsense";
    expect(tabOf(memory, "media") == "camera", "a section opens on the tab it was left on");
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

    const auto migrated = readSections("tab\tphone\tmedia\ndevice\tphone\tpc-2\n");
    expect(migrated.devices.at("media") == "pc-2" && tabOf(migrated, "media") == "sound"
        && tabOf(migrated, "phone") == "notifications", "old Phone media selection migrates");
    expect(readSections("device\tphone\tphone-2\ndevice\tmedia\tpc-3\n").devices.at("media") == "pc-3",
        "an explicit Media selection survives migration");
    expect(memory.allows("media", "camera"), "Camera tab is visible");
    memory.setFeature("camera", false);
    expect(!memory.allows("media", "camera") && memory.allows("media", "microphone"),
        "Camera and microphone are independently visible");
    expect(tabOf(memory, "media") == "sound", "A hidden Media tab falls back to Sound");
    memory.setFeature("microphone", false);
    memory.setFeature("sound", false);
    expect(!memory.showsSection("media"), "A section with all Media tabs hidden disappears");
    memory.setSection("media", true);
    expect(memory.visibleTabs("media").size() == 3, "Enabling Media restores its features");
    memory.setFeature("calendar", false);
    expect(dataOf(memory) == "photos", "A hidden saved data page falls back to Photos");
    expect(!memory.allows("phone", "data", "calendar"), "Shortcuts cannot open a hidden data page");
    memory.setFeature("photos", false);
    memory.setFeature("contacts", false);
    expect(!memory.allows("phone", "data") && dataOf(memory).empty(), "Phone data hides with its last page");
    memory.setSection("phone", false);
    expect(!memory.showsSection("phone") && memory.visibleTabs("phone").empty(), "Hiding Phone hides every tab");
    memory.setSection("phone", true);
    expect(!memory.allows("phone", "data") && memory.showsSection("media"), "Phone and Media visibility are independent");
    for (const auto& tab : sectionTabs("share")) {
        memory.setFeature(tab.key, false);
    }
    expect(!memory.showsSection("share"), "A section without visible tabs is hidden");
    memory.setSection("share", true);
    expect(memory.visibleTabs("share").size() == 3, "Enabling an empty section restores its features");
    memory.setSection("devices", false);
    expect(memory.showsSection("devices") && memory.showsSection("settings"), "Devices and Settings stay available");
    expect(readSections(writeSections(memory)).hidden == memory.hidden, "Hidden items survive restart");

    std::cout << checks << " checks passed\n";
    return 0;
}
