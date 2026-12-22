#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace nexus {

struct WebPermissions {
    bool deviceInfo = true;
    bool files = false;
    bool clipboard = false;
    bool handoff = false;
    bool screen = false;
    bool remoteInput = false;
    bool media = false;
    bool notifications = false;
    bool deviceControl = false;
};

struct WebBrowser {
    std::string deviceId;
    std::string name;
    std::string platform = "web";
    bool connected = false;
    int activeSessions = 0;
    std::uint64_t createdUnix = 0;
    std::uint64_t lastSeenUnix = 0;
    WebPermissions permissions;
};

struct WebActivity {
    bool screen = false;
    int screenViewers = 0;
    int screenFps = 0;
    std::uint64_t screenFrames = 0;
    std::uint64_t screenDropped = 0;
    bool input = false;
    std::uint64_t inputDropped = 0;
    bool camera = false;
    bool microphone = false;
    bool sound = false;
    std::uint64_t mediaAudioBlocks = 0;
    std::uint64_t mediaVideoFrames = 0;
    std::uint64_t mediaVideoDropped = 0;
};

// The local Nexus Web server as the core describes it in nexus_web_status.
struct WebStatus {
    bool enabled = false;
    bool preferred = false;
    std::string url;
    std::vector<std::string> urls;
    std::string bootstrapUrl;
    unsigned short httpsPort = 0;
    unsigned short bootstrapPort = 0;
    std::string pairingCode;
    std::uint64_t pairingCodeExpiresUnix = 0;
    std::string qrSvg;
    std::vector<std::string> qrMatrix;
    std::string certificateFingerprint;
    std::string hostname;
    std::vector<WebBrowser> browsers;
    WebActivity activity;

    static WebStatus disabled();
    // The core's status JSON; broken or missing text gives the disabled state.
    static WebStatus parse(const std::string& json);
};

bool sameWebStatus(const WebStatus& left, const WebStatus& right);

}
