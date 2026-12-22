#include "WebRules.hpp"

#include <algorithm>

namespace nexus {

const std::vector<WebPermission>& allWebPermissions() {
    static const std::vector<WebPermission> all = {
        WebPermission::DeviceInfo,
        WebPermission::Files,
        WebPermission::Clipboard,
        WebPermission::Handoff,
        WebPermission::Screen,
        WebPermission::RemoteInput,
        WebPermission::Media,
        WebPermission::Notifications,
        WebPermission::DeviceControl,
    };
    return all;
}

const char* webPermissionKey(WebPermission permission) {
    switch (permission) {
    case WebPermission::DeviceInfo: return "device-info";
    case WebPermission::Files: return "files";
    case WebPermission::Clipboard: return "clipboard";
    case WebPermission::Handoff: return "handoff";
    case WebPermission::Screen: return "screen";
    case WebPermission::RemoteInput: return "remote-input";
    case WebPermission::Media: return "media";
    case WebPermission::Notifications: return "notifications";
    case WebPermission::DeviceControl: return "device-control";
    }
    return "device-info";
}

const char* webPermissionTitle(WebPermission permission) {
    switch (permission) {
    case WebPermission::DeviceInfo: return "Device name and capabilities";
    case WebPermission::Files: return "Files";
    case WebPermission::Clipboard: return "Clipboard";
    case WebPermission::Handoff: return "Handoff";
    case WebPermission::Screen: return "Screen";
    case WebPermission::RemoteInput: return "Mouse and keyboard";
    case WebPermission::Media: return "Camera and microphone";
    case WebPermission::Notifications: return "Notifications";
    case WebPermission::DeviceControl: return "Device control";
    }
    return "Device name and capabilities";
}

bool webPermissionAllows(const WebPermissions& permissions, WebPermission permission) {
    switch (permission) {
    case WebPermission::DeviceInfo: return permissions.deviceInfo;
    case WebPermission::Files: return permissions.files;
    case WebPermission::Clipboard: return permissions.clipboard;
    case WebPermission::Handoff: return permissions.handoff;
    case WebPermission::Screen: return permissions.screen;
    case WebPermission::RemoteInput: return permissions.remoteInput;
    case WebPermission::Media: return permissions.media;
    case WebPermission::Notifications: return permissions.notifications;
    case WebPermission::DeviceControl: return permissions.deviceControl;
    }
    return false;
}

WebPermissions webPermissionWith(WebPermissions permissions, WebPermission permission, bool allowed) {
    switch (permission) {
    case WebPermission::DeviceInfo: permissions.deviceInfo = allowed; break;
    case WebPermission::Files: permissions.files = allowed; break;
    case WebPermission::Clipboard: permissions.clipboard = allowed; break;
    case WebPermission::Handoff: permissions.handoff = allowed; break;
    case WebPermission::Screen: permissions.screen = allowed; break;
    case WebPermission::RemoteInput: permissions.remoteInput = allowed; break;
    case WebPermission::Media: permissions.media = allowed; break;
    case WebPermission::Notifications: permissions.notifications = allowed; break;
    case WebPermission::DeviceControl: permissions.deviceControl = allowed; break;
    }
    return permissions;
}

long long webCodeRemaining(std::uint64_t expiresUnix, std::uint64_t nowUnix) {
    if (expiresUnix <= nowUnix) {
        return 0;
    }
    return static_cast<long long>(std::min<std::uint64_t>(expiresUnix - nowUnix, 86400ULL));
}

std::string webRemainingText(long long seconds) {
    if (seconds <= 0) {
        return "0:00";
    }
    const long long minutes = seconds / 60;
    const long long rest = seconds % 60;
    return std::to_string(minutes) + ":" + (rest < 10 ? "0" : "") + std::to_string(rest);
}

}
