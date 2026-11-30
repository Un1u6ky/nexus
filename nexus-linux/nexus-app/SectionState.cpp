#include "SectionState.hpp"

#include <algorithm>
#include <sstream>

namespace nexus {

const std::vector<SectionTab>& sectionTabs(const std::string& section) {
    static const std::map<std::string, std::vector<SectionTab>> tabs = {
        {"share", {{"files", "Files"}, {"clipboard", "Clipboard"}, {"handoff", "Handoff"}}},
        {"screen", {{"desktop", "Remote desktop"}, {"display", "Display"}, {"pointer", "Pointer"}}},
        {"phone", {{"notifications", "Notifications"}, {"calls", "Calls"}, {"media", "Camera and sound"}, {"data", "Phone data"}}},
    };
    static const std::vector<SectionTab> none;
    const auto found = tabs.find(section);
    return found == tabs.end() ? none : found->second;
}

const std::vector<SectionTab>& dataTabs() {
    static const std::vector<SectionTab> tabs = {{"photos", "Photos"}, {"contacts", "Contacts"}, {"calendar", "Calendar"}};
    return tabs;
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
    const auto& tabs = sectionTabs(section);
    if (tabs.empty()) {
        return {};
    }
    const auto saved = memory.tabs.find(section);
    if (saved != memory.tabs.end() && std::any_of(tabs.begin(), tabs.end(), [&](const SectionTab& tab) { return tab.key == saved->second; })) {
        return saved->second;
    }
    return tabs.front().key;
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
        } else if (kind == "data") {
            const auto& tabs = dataTabs();
            if (std::any_of(tabs.begin(), tabs.end(), [&](const SectionTab& tab) { return tab.key == value; })) {
                memory.data = value;
            }
        }
    }
    return memory;
}

}
