#include "DeviceFacts.hpp"

#include <algorithm>
#include <cctype>
#include <dirent.h>
#include <fstream>
#include <sstream>

namespace nexus {
namespace {

std::string trim(std::string text) {
    const auto first = text.find_first_not_of(" \t\r\n");
    if (first == std::string::npos) {
        return {};
    }
    const auto last = text.find_last_not_of(" \t\r\n");
    return text.substr(first, last - first + 1);
}

std::string readFile(const std::string& path) {
    std::ifstream file(path);
    std::stringstream text;
    text << file.rdbuf();
    return trim(text.str());
}

std::string cap(std::string text) {
    if (text.size() > 128) {
        text.resize(128);
    }
    return text;
}

bool placeholder(const std::string& text) {
    std::string lower = text;
    std::transform(lower.begin(), lower.end(), lower.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    return lower.empty() || lower.find("to be filled") != std::string::npos || lower == "default string" || lower == "system product name" || lower == "system manufacturer" || lower == "o.e.m.";
}

}

std::string modelFrom(const std::string& vendor, const std::string& product) {
    const std::string maker = placeholder(trim(vendor)) ? "" : trim(vendor);
    const std::string name = placeholder(trim(product)) ? "" : trim(product);
    std::string model = trim(maker + " " + name);
    return cap(model.empty() ? "Linux PC" : model);
}

std::string systemFrom(const std::string& osRelease) {
    std::istringstream lines(osRelease);
    std::string line;
    std::string pretty;
    std::string name;
    while (std::getline(lines, line)) {
        const auto equals = line.find('=');
        if (equals == std::string::npos) {
            continue;
        }
        const std::string key = line.substr(0, equals);
        std::string value = trim(line.substr(equals + 1));
        if (value.size() >= 2 && (value.front() == '"' || value.front() == '\'')) {
            value = value.substr(1, value.size() - 2);
        }
        if (key == "PRETTY_NAME") pretty = value;
        if (key == "NAME") name = value;
    }
    return cap(!pretty.empty() ? pretty : !name.empty() ? name : "Linux");
}

BatteryReading batteryFrom(const std::string& status, const std::string& capacity) {
    BatteryReading reading;
    const std::string text = trim(status);
    try {
        const int value = std::stoi(trim(capacity));
        reading.percent = std::clamp(value, 0, 100);
    } catch (...) {
        reading.percent = -1;
    }
    if (text == "Charging") reading.state = "charging";
    else if (text == "Full" || text == "Not charging") reading.state = "full";
    else if (text == "Discharging") reading.state = "unplugged";
    else reading.state = "none";
    if (reading.state == "none") {
        reading.percent = -1;
    }
    return reading;
}

std::string batteryLine(int percent, const std::string& state) {
    const bool known = percent >= 0;
    const std::string value = std::to_string(percent) + "%";
    if (state == "charging") return known ? value + ", charging" : "Charging";
    if (state == "full") return known ? value + ", full" : "Full";
    if (state == "unplugged") return known ? value : "On battery";
    return "No battery";
}

bool sharesDetails(const std::vector<std::string>& capabilities) {
    std::vector<std::string> list;
    for (const auto& name : capabilities) {
        if (!name.empty()) list.push_back(name);
    }
    return std::find(list.begin(), list.end(), "device-context") != list.end() || list.empty() || (list.size() == 1 && list[0] == "file-transfer");
}

DeviceFacts readDeviceFacts(const std::string& root) {
    DeviceFacts facts;
    facts.model = modelFrom(readFile(root + "/sys/class/dmi/id/sys_vendor"), readFile(root + "/sys/class/dmi/id/product_name"));
    std::string release = readFile(root + "/etc/os-release");
    if (release.empty()) {
        release = readFile(root + "/usr/lib/os-release");
    }
    facts.systemName = systemFrom(release);
    const std::string supplies = root + "/sys/class/power_supply";
    if (DIR* dir = opendir(supplies.c_str())) {
        while (dirent* entry = readdir(dir)) {
            const std::string name = entry->d_name;
            if (name.rfind("BAT", 0) != 0) {
                continue;
            }
            const auto reading = batteryFrom(readFile(supplies + "/" + name + "/status"), readFile(supplies + "/" + name + "/capacity"));
            facts.percent = reading.percent;
            facts.state = reading.state;
            break;
        }
        closedir(dir);
    }
    return facts;
}

std::string writeDetails(const std::map<std::string, DeviceDetail>& details) {
    std::string text;
    const auto clean = [](std::string value) {
        std::replace(value.begin(), value.end(), '\t', ' ');
        std::replace(value.begin(), value.end(), '\n', ' ');
        return value;
    };
    for (const auto& [id, detail] : details) {
        text += id + "\t" + clean(detail.model) + "\t" + clean(detail.systemName) + "\t" + std::to_string(detail.percent) + "\t" + clean(detail.state) + "\t" + std::to_string(detail.updated) + "\n";
    }
    return text;
}

std::map<std::string, DeviceDetail> readDetails(const std::string& text) {
    std::map<std::string, DeviceDetail> details;
    std::istringstream lines(text);
    std::string line;
    while (std::getline(lines, line)) {
        std::vector<std::string> parts;
        std::string part;
        std::istringstream fields(line);
        while (std::getline(fields, part, '\t')) {
            parts.push_back(part);
        }
        if (parts.size() < 6 || parts[0].empty()) {
            continue;
        }
        DeviceDetail detail;
        detail.model = parts[1];
        detail.systemName = parts[2];
        try {
            detail.percent = std::stoi(parts[3]);
            detail.updated = std::stoll(parts[5]);
        } catch (...) {
            continue;
        }
        detail.state = parts[4].empty() ? "none" : parts[4];
        details[parts[0]] = detail;
    }
    return details;
}

bool shouldAsk(std::optional<std::int64_t> updatedMs, std::optional<std::int64_t> askedMs, bool pageDue, std::int64_t nowMs) {
    const bool stale = !updatedMs || nowMs - *updatedMs >= 30000;
    const bool rested = !askedMs || nowMs - *askedMs >= 2000;
    return (pageDue || stale) && rested;
}

}
