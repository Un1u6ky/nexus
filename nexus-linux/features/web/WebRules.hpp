#pragma once

#include "WebStatus.hpp"

#include <string>
#include <vector>

namespace nexus {

enum class WebPermission {
    DeviceInfo,
    Files,
    Clipboard,
    Handoff,
    Screen,
    RemoteInput,
    Media,
    Notifications,
    DeviceControl,
};

const std::vector<WebPermission>& allWebPermissions();
// The name the core's C ABI expects.
const char* webPermissionKey(WebPermission permission);
// English label; the window translates it.
const char* webPermissionTitle(WebPermission permission);
bool webPermissionAllows(const WebPermissions& permissions, WebPermission permission);
WebPermissions webPermissionWith(WebPermissions permissions, WebPermission permission, bool allowed);

// Whole seconds until the code expires, 0 when it is due, capped at a day.
long long webCodeRemaining(std::uint64_t expiresUnix, std::uint64_t nowUnix);
// "4:59" for the expiry note.
std::string webRemainingText(long long seconds);

}
