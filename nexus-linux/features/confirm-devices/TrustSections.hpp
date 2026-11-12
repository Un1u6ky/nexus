#pragma once

#include "DeviceList.hpp"

#include <string>
#include <vector>

namespace nexus {

struct TrustCard {
    std::string id;
    std::string title;
    std::string caption;
    std::string platform;
    bool canConfirm = false;
};

struct TrustSections {
    std::vector<TrustCard> waiting;
    std::vector<TrustCard> confirmed;
    std::vector<TrustCard> blocked;
};

// The Confirm devices page, as on Windows: waiting devices that are online and unknown,
// confirmed and blocked records, each sorted by name ignoring case.
TrustSections trustSections(const std::vector<Device>& devices, const std::vector<TrustedRecord>& records, const std::string& localId);
std::string platformName(const std::string& platform);
// How the device is reached, as on Windows: "LAN · BLE · Online", or "Offline".
std::string presence(const Device& device);

}
