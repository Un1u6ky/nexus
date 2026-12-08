#pragma once

#include <map>
#include <set>
#include <string>
#include <vector>

namespace nexus {

// The frame of the window without Qt: the tabs of each section, the tab and the device each section
// was left on, and which device a section's menu shows. Kept between runs in window-sections.txt.

struct SectionTab {
    // The key the code compares and stores.
    std::string key;
    // The English name the bar shows through L::t.
    std::string name;
};

// The tabs of share, screen, and phone in the order the bar shows them; empty for devices and settings.
const std::vector<SectionTab>& sectionTabs(const std::string& section);
// The second row under Phone › Phone data: photos, contacts, calendar.
const std::vector<SectionTab>& dataTabs();
// Each tab contains one feature, except Camera and sound and Phone data.
std::vector<SectionTab> tabFeatures(const SectionTab& tab);

struct MenuDevice {
    std::string id;
    bool online = false;
};

// The device a section shows: the saved one while it is still listed (also when it is not online),
// else the first one online, else the first one, else none.
std::string chooseDevice(const std::vector<MenuDevice>& listed, const std::string& saved);

struct SectionMemory {
    // Section key to tab key.
    std::map<std::string, std::string> tabs;
    // Section key to device id.
    std::map<std::string, std::string> devices;
    std::string data = "photos";
    std::set<std::string> hidden;

    bool sectionEnabled(const std::string& section) const;
    bool featureEnabled(const std::string& feature) const;
    bool showsSection(const std::string& section) const;
    bool allows(const std::string& section, const std::string& tab, const std::string& feature = {}) const;
    std::vector<SectionTab> visibleTabs(const std::string& section) const;
    std::vector<SectionTab> visibleData() const;
    void setSection(const std::string& section, bool enabled);
    void setFeature(const std::string& feature, bool enabled);
};

// The tab a section opens on: the saved one while the section still has it, else its first tab.
std::string tabOf(const SectionMemory& memory, const std::string& section);
std::string dataOf(const SectionMemory& memory);
// One tab-separated line per entry: "tab", "device", "data", or "hidden", then the section and the value.
std::string writeSections(const SectionMemory& memory);
SectionMemory readSections(const std::string& text);

}
