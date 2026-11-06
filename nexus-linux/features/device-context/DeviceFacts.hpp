#pragma once

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>

namespace nexus {

struct DeviceFacts {
    std::string model;
    std::string systemName;
    int percent = -1;
    std::string state = "none";
};

struct BatteryReading {
    int percent = -1;
    std::string state = "none";
};

// This computer's model, system, and battery, from /sys and /etc/os-release.
DeviceFacts readDeviceFacts(const std::string& root = "");
std::string modelFrom(const std::string& vendor, const std::string& product);
std::string systemFrom(const std::string& osRelease);
// One battery's sysfs status and capacity: Charging, Discharging, Full, Not charging.
BatteryReading batteryFrom(const std::string& status, const std::string& capacity);
// The same battery line as Windows.
std::string batteryLine(int percent, const std::string& state);
// A peer shares details when it lists device-context, lists nothing, or only file-transfer.
bool sharesDetails(const std::vector<std::string>& capabilities);

struct DeviceDetail {
    std::string model;
    std::string systemName;
    int percent = -1;
    std::string state = "none";
    std::int64_t updated = 0;
};

// Saved details of trusted devices, one tab-separated line each.
std::string writeDetails(const std::map<std::string, DeviceDetail>& details);
std::map<std::string, DeviceDetail> readDetails(const std::string& text);

// When to ask a trusted peer again, as on Windows: no details, details 30 s old,
// or the page open for 30 s; never more than once in 2 s.
bool shouldAsk(std::optional<std::int64_t> updatedMs, std::optional<std::int64_t> askedMs, bool pageDue, std::int64_t nowMs);

}
