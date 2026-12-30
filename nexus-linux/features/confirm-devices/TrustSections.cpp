#include "TrustSections.hpp"

#include <algorithm>
#include <cctype>

namespace nexus {
namespace {

std::string lower(std::string text) {
    std::transform(text.begin(), text.end(), text.begin(), [](unsigned char letter) { return static_cast<char>(std::tolower(letter)); });
    return text;
}

void sortByName(std::vector<TrustCard>& cards) {
    std::stable_sort(cards.begin(), cards.end(), [](const TrustCard& left, const TrustCard& right) {
        return lower(left.title) < lower(right.title);
    });
}

bool has(const std::vector<std::string>& list, const std::string& name) {
    return std::find(list.begin(), list.end(), name) != list.end();
}

}

std::string platformName(const std::string& platform) {
    const std::string name = lower(platform);
    if (name == "macos") return "Mac";
    if (name == "windows") return "Windows";
    if (name == "ios") return "iPhone";
    if (name == "ipados") return "iPadOS";
    if (name == "android" || name == "android-tablet") return "Android";
    if (name == "linux") return "Linux";
    if (name == "web") return "Web";
    return "Computer";
}

std::string presence(const Device& device) {
    std::string text;
    if (device.online && device.lan) text += "LAN · ";
    if (device.online && device.bluetooth) text += "BLE · ";
    return text + (device.online ? "Online" : "Offline");
}

TrustSections trustSections(const std::vector<Device>& devices, const std::vector<TrustedRecord>& records, const std::string& localId) {
    TrustSections sections;
    for (const auto& device : devices) {
        if (device.trust != 0 || !device.online || device.id == localId) {
            continue;
        }
        TrustCard card;
        card.id = device.id;
        card.title = device.name.empty() ? "Device" : device.name;
        card.platform = presentationPlatform(device.platform, device.capabilities);
        card.caption = platformName(card.platform) + " · " + presence(device);
        card.canConfirm = has(device.capabilities, "file-transfer") || device.bluetooth;
        sections.waiting.push_back(std::move(card));
    }
    for (const auto& record : records) {
        if (record.id == localId) {
            continue;
        }
        TrustCard card;
        card.id = record.id;
        const auto live = std::find_if(devices.begin(), devices.end(), [&](const Device& device) { return device.id == record.id; });
        const std::string shown = presentationPlatform(record.platform, live != devices.end() ? live->capabilities : std::vector<std::string>{});
        card.platform = shown;
        if (record.trust == 1) {
            card.title = record.name.empty() ? "Device" : record.name;
            card.caption = platformName(shown) + " · " + (live != devices.end() && live->online ? presence(*live) : std::string("Offline"));
            sections.confirmed.push_back(std::move(card));
        } else if (record.trust == 2) {
            card.title = record.name.empty() ? "Blocked device" : record.name;
            card.caption = platformName(shown);
            sections.blocked.push_back(std::move(card));
        }
    }
    sortByName(sections.waiting);
    sortByName(sections.confirmed);
    sortByName(sections.blocked);
    return sections;
}

}
