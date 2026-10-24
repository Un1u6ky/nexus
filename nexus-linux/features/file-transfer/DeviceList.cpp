#include "DeviceList.hpp"

#include <algorithm>

namespace nexus {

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
    std::string text = device.platform.empty() ? "unknown" : device.platform;
    if (device.lan) {
        text += " · LAN";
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

std::string deviceDetail(const Device& device) {
    std::string text = deviceSummary(device);
    if (!device.host.empty() && device.port > 0) {
        text += " · " + device.host + ":" + std::to_string(device.port);
    }
    return text;
}

}
