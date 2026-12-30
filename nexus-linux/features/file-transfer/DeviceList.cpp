#include "DeviceList.hpp"

#include <algorithm>
#include <cctype>

namespace nexus {

namespace {

std::string lowerText(std::string text) {
    std::transform(text.begin(), text.end(), text.begin(), [](unsigned char letter) { return static_cast<char>(std::tolower(letter)); });
    return text;
}

// The core lists one device once, but which of its ids it keeps can change from one second to the next:
// a rotating id it cannot read back, or the id of a session that comes and goes. Same name, system,
// and address is the same device.
bool sameDevice(const Device& held, const Device& live) {
    return live.online && live.id != held.id && live.name == held.name && live.platform == held.platform
        && (held.host.empty() || held.host == live.host);
}

}

std::string presentationPlatform(const std::string& platform, const std::vector<std::string>& capabilities, const std::string& system) {
    const std::string name = lowerText(platform);
    const bool phoneClient = std::any_of(capabilities.begin(), capabilities.end(), [](const std::string& capability) {
        return lowerText(capability) == "phone-client";
    });
    if (name == "android" && phoneClient) {
        return "android-tablet";
    }
    if (name == "ios" && (phoneClient || lowerText(system).rfind("ipados", 0) == 0)) {
        return "ipados";
    }
    return platform;
}

std::vector<Device> keepDevices(const std::vector<Device>& found, std::map<std::string, HeldDevice>& held, std::int64_t nowMs) {
    std::map<std::string, Device> byId;
    for (const auto& device : found) {
        byId[device.id] = device;
        if (device.online) {
            held[device.id] = HeldDevice{device, nowMs};
        }
    }

    std::vector<std::string> drop;
    for (const auto& [id, entry] : held) {
        const auto current = byId.find(id);
        const bool present = current != byId.end();
        if (present && current->second.online) {
            continue;
        }
        if (present && current->second.trust != entry.device.trust) {
            drop.push_back(id);
            continue;
        }
        const Device& was = entry.device;
        const bool listedAgain = std::any_of(found.begin(), found.end(), [&was](const Device& live) { return sameDevice(was, live); });
        if (!present && listedAgain) {
            drop.push_back(id);
            continue;
        }
        if (nowMs - entry.seenMs < kHoldMs) {
            byId[id] = entry.device;
        } else {
            drop.push_back(id);
        }
    }
    for (const auto& id : drop) {
        held.erase(id);
    }

    std::vector<Device> rows;
    rows.reserve(byId.size());
    for (const auto& [_, device] : byId) {
        rows.push_back(device);
    }
    return rows;
}

std::optional<SendAddress> sendTarget(const std::vector<Device>& rows, const std::string& selectedId) {
    if (selectedId.empty()) {
        return std::nullopt;
    }
    const auto found = std::find_if(rows.begin(), rows.end(), [&](const Device& device) { return device.id == selectedId; });
    if (found == rows.end() || !found->online || found->trust == 2 || !found->lan || found->host.empty() || found->port <= 0) {
        return std::nullopt;
    }
    const auto canSend = std::find(found->capabilities.begin(), found->capabilities.end(), "file-transfer");
    if (canSend == found->capabilities.end()) {
        return std::nullopt;
    }
    return SendAddress{found->id, found->host, found->port};
}

std::string deviceSummary(const Device& device) {
    const std::string shown = presentationPlatform(device.platform, device.capabilities);
    std::string text = shown.empty() ? "unknown" : shown == "android-tablet" ? "android" : shown;
    if (device.lan) {
        text += device.direct ? " · Nexus Direct" : " · LAN";
    }
    if (device.bluetooth) {
        text += " · BLE";
    }
    if (device.trust == 1) {
        text += " · Trusted";
    }
    if (device.trust == 2) {
        text += " · Blocked";
    }
    text += device.online ? " · Online" : " · Offline";
    return text;
}

}
