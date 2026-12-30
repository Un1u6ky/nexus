#pragma once

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace nexus {

struct Device {
    std::string id;
    std::string name;
    std::string platform;
    std::string host;
    std::string fingerprint;
    int port = 0;
    int trust = 0;
    bool online = true;
    bool lan = false;
    bool bluetooth = false;
    std::vector<std::string> capabilities;
    bool direct = false;
};

struct SendAddress {
    std::string id;
    std::string host;
    int port = 0;
};

struct HeldDevice {
    Device device;
    std::int64_t seenMs = 0;
};

struct Transfer {
    std::string id;
    std::string name;
    std::uint64_t done = 0;
    std::uint64_t total = 0;
    std::string status;
    bool finished = false;
    // Where the first received file was saved; empty for a file that was sent.
    std::string path;
};

struct TrustedRecord {
    std::string id;
    std::string name;
    std::string platform;
    std::string fingerprint;
    int trust = 0;
};

inline constexpr std::int64_t kHoldMs = 12000;

// Presentation-only platform: iPad and Android tablets announce `phone-client`; saved iPadOS also identifies an iPad.
std::string presentationPlatform(const std::string& platform, const std::vector<std::string>& capabilities, const std::string& system = {});

std::vector<Device> keepDevices(const std::vector<Device>& found, std::map<std::string, HeldDevice>& held, std::int64_t nowMs);
std::optional<SendAddress> sendTarget(const std::vector<Device>& rows, const std::string& selectedId);
std::string deviceSummary(const Device& device);

}
