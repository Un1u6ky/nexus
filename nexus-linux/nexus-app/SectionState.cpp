#include "SectionState.hpp"

#include <algorithm>
#include <sstream>

namespace nexus {

const std::vector<SectionTab>& sectionTabs(const std::string& section) {
    static const std::map<std::string, std::vector<SectionTab>> tabs = {
        {"share", {{"files", "Files"}, {"clipboard", "Clipboard"}, {"handoff", "Handoff"}}},
        {"screen", {{"desktop", "Remote desktop"}, {"display", "Display"}, {"pointer", "Pointer"}}},
        {"phone", {{"notifications", "Notifications"}, {"calls", "Calls & Messages"}, {"data", "Phone data"}}},
        {"media", {{"sound", "Sound"}, {"camera", "Camera"}, {"microphone", "Microphone"}}},
    };
    static const std::vector<SectionTab> none;
    const auto found = tabs.find(section);
    return found == tabs.end() ? none : found->second;
}

const std::vector<SectionTab>& dataTabs() {
    static const std::vector<SectionTab> tabs = {{"photos", "Photos"}, {"contacts", "Contacts"}, {"calendar", "Calendar"}};
    return tabs;
}

std::vector<SectionTab> tabFeatures(const SectionTab& tab) {
    if (tab.key == "data") {
        return dataTabs();
    }
    return {tab};
}

bool SectionMemory::sectionEnabled(const std::string& section) const {
    return sectionTabs(section).empty() || hidden.count("section." + section) == 0;
}

bool SectionMemory::featureEnabled(const std::string& feature) const {
    return hidden.count("feature." + feature) == 0;
}

bool SectionMemory::showsSection(const std::string& section) const {
    return sectionTabs(section).empty() || !visibleTabs(section).empty();
}

bool SectionMemory::allows(const std::string& section, const std::string& tab, const std::string& feature) const {
    const auto tabs = visibleTabs(section);
    const auto found = std::find_if(tabs.begin(), tabs.end(), [&](const SectionTab& item) { return item.key == tab; });
    if (found == tabs.end()) {
        return false;
    }
    if (feature.empty()) {
        return true;
    }
    const auto features = tabFeatures(*found);
    return featureEnabled(feature) && std::any_of(features.begin(), features.end(),
        [&](const SectionTab& item) { return item.key == feature; });
}

std::vector<SectionTab> SectionMemory::visibleTabs(const std::string& section) const {
    std::vector<SectionTab> visible;
    if (sectionEnabled(section)) {
        for (const auto& tab : sectionTabs(section)) {
            const auto features = tabFeatures(tab);
            if (std::any_of(features.begin(), features.end(), [&](const SectionTab& feature) { return featureEnabled(feature.key); })) {
                visible.push_back(tab);
            }
        }
    }
    return visible;
}

std::vector<SectionTab> SectionMemory::visibleData() const {
    std::vector<SectionTab> visible;
    if (sectionEnabled("phone")) {
        for (const auto& tab : dataTabs()) {
            if (featureEnabled(tab.key)) {
                visible.push_back(tab);
            }
        }
    }
    return visible;
}

void SectionMemory::setSection(const std::string& section, bool enabled) {
    if (sectionTabs(section).empty()) {
        return;
    }
    const auto key = "section." + section;
    if (!enabled) {
        hidden.insert(key);
        return;
    }
    hidden.erase(key);
    if (!showsSection(section)) {
        for (const auto& tab : sectionTabs(section)) {
            for (const auto& feature : tabFeatures(tab)) {
                setFeature(feature.key, true);
            }
        }
    }
}

void SectionMemory::setFeature(const std::string& feature, bool enabled) {
    if (enabled) {
        hidden.erase("feature." + feature);
    } else {
        hidden.insert("feature." + feature);
    }
}

std::string chooseDevice(const std::vector<MenuDevice>& listed, const std::string& saved) {
    if (!saved.empty() && std::any_of(listed.begin(), listed.end(), [&](const MenuDevice& device) { return device.id == saved; })) {
        return saved;
    }
    const auto online = std::find_if(listed.begin(), listed.end(), [](const MenuDevice& device) { return device.online; });
    if (online != listed.end()) {
        return online->id;
    }
    return listed.empty() ? std::string() : listed.front().id;
}

std::string tabOf(const SectionMemory& memory, const std::string& section) {
    const auto tabs = memory.visibleTabs(section);
    if (tabs.empty()) {
        return {};
    }
    const auto saved = memory.tabs.find(section);
    if (saved != memory.tabs.end() && std::any_of(tabs.begin(), tabs.end(), [&](const SectionTab& tab) { return tab.key == saved->second; })) {
        return saved->second;
    }
    return tabs.front().key;
}

std::string dataOf(const SectionMemory& memory) {
    const auto tabs = memory.visibleData();
    if (std::any_of(tabs.begin(), tabs.end(), [&](const SectionTab& tab) { return tab.key == memory.data; })) {
        return memory.data;
    }
    return tabs.empty() ? std::string() : tabs.front().key;
}

std::string writeSections(const SectionMemory& memory) {
    std::ostringstream out;
    for (const auto& [section, tab] : memory.tabs) {
        out << "tab\t" << section << '\t' << tab << '\n';
    }
    for (const auto& [section, id] : memory.devices) {
        if (!id.empty()) {
            out << "device\t" << section << '\t' << id << '\n';
        }
    }
    out << "data\t\t" << memory.data << '\n';
    for (const auto& item : memory.hidden) {
        out << "hidden\t\t" << item << '\n';
    }
    return out.str();
}

SectionMemory readSections(const std::string& text) {
    SectionMemory memory;
    std::istringstream in(text);
    std::string line;
    while (std::getline(in, line)) {
        const auto first = line.find('\t');
        const auto second = first == std::string::npos ? std::string::npos : line.find('\t', first + 1);
        if (second == std::string::npos) {
            continue;
        }
        const std::string kind = line.substr(0, first);
        const std::string section = line.substr(first + 1, second - first - 1);
        std::string value = line.substr(second + 1);
        if (!value.empty() && value.back() == '\r') {
            value.pop_back();
        }
        if (value.empty() || value.find('\t') != std::string::npos) {
            continue;
        }
        if (kind == "tab" && !section.empty()) {
            memory.tabs[section] = value;
        } else if (kind == "device" && !section.empty()) {
            memory.devices[section] = value;
        } else if (kind == "hidden" && section.empty()) {
            memory.hidden.insert(value);
        } else if (kind == "data") {
            const auto& tabs = dataTabs();
            if (std::any_of(tabs.begin(), tabs.end(), [&](const SectionTab& tab) { return tab.key == value; })) {
                memory.data = value;
            }
        }
    }
    // Older versions kept media inside Phone. Preserve its selected device on upgrade.
    if (!memory.devices.count("media") && memory.devices.count("phone")) {
        memory.devices["media"] = memory.devices.at("phone");
    }
    if (memory.tabs.count("phone") && memory.tabs.at("phone") == "media") {
        memory.tabs.erase("phone");
    }
    return memory;
}

}
