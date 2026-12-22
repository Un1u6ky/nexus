#include "WebRules.hpp"
#include "WebStatus.hpp"

#include <cstdlib>
#include <iostream>

namespace {

void expect(bool value, const char* what) {
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

}

int main() {
    using namespace nexus;

    const std::string json =
        R"({"enabled":true,"preferred":true,"url":"https://nexus-test.local:47624/","urls":["https://nexus-test.local:47624/","https://192.168.1.5:47624/"],)"
        R"("bootstrapUrl":"http://nexus-test.local:47625/","httpsPort":47624,"bootstrapPort":47625,)"
        R"("pairingCode":"1234 5678","pairingCodeExpiresUnix":1234567890,"qrSvg":"<svg/>","qrMatrix":["101","010"],)"
        R"("certificateFingerprint":"AA:BB","hostname":"nexus-test.local","browsers":[{"deviceId":"6f1c2a90-1111-4222-8333-944455556666",)"
        R"("name":"Test \"iPad\"","platform":"web","connected":true,"activeSessions":1,"createdUnix":1,"lastSeenUnix":2,)"
        R"("permissions":{"deviceInfo":true,"files":true,"clipboard":false,"handoff":false,"screen":false,"remoteInput":true,"media":false,"notifications":false,"deviceControl":false}}],)"
        R"("activity":{"screen":true,"screenViewers":1,"screenFps":60,"screenFrames":10,"screenDropped":2,"input":true,"inputDropped":3,"camera":true,"microphone":false,"sound":true,"mediaAudioBlocks":4,"mediaVideoFrames":5,"mediaVideoDropped":6}})";

    const WebStatus status = WebStatus::parse(json);
    expect(status.enabled && status.preferred, "the server state is read");
    expect(status.url == "https://nexus-test.local:47624/", "the HTTPS address is read");
    expect(status.urls.size() == 2 && status.urls[1] == "https://192.168.1.5:47624/", "the address list is read");
    expect(status.bootstrapUrl == "http://nexus-test.local:47625/", "the setup address is read");
    expect(status.httpsPort == 47624 && status.bootstrapPort == 47625, "the ports are read");
    expect(status.pairingCode == "1234 5678" && status.pairingCodeExpiresUnix == 1234567890, "the one-time code is read");
    expect(status.qrMatrix.size() == 2 && status.qrMatrix[0] == "101", "the QR matrix is read");
    expect(status.certificateFingerprint == "AA:BB" && status.hostname == "nexus-test.local", "the certificate and host are read");
    expect(status.browsers.size() == 1, "the browser list is read");
    const WebBrowser& browser = status.browsers.front();
    expect(browser.deviceId == "6f1c2a90-1111-4222-8333-944455556666", "the browser id is read");
    expect(browser.name == "Test \"iPad\"", "a quoted browser name is read");
    expect(browser.connected && browser.activeSessions == 1 && browser.lastSeenUnix == 2, "the browser state is read");
    expect(browser.permissions.deviceInfo && browser.permissions.files && browser.permissions.remoteInput, "the granted permissions are read");
    expect(!browser.permissions.clipboard && !browser.permissions.screen && !browser.permissions.deviceControl, "the missing permissions are off");
    expect(status.activity.screen && status.activity.input && status.activity.camera && !status.activity.microphone && status.activity.sound, "browser activity is read");
    expect(status.activity.screenFps == 60 && status.activity.screenDropped == 2 && status.activity.inputDropped == 3 && status.activity.mediaVideoDropped == 6, "activity counters are read");

    expect(sameWebStatus(status, WebStatus::parse(json)), "the same status compares equal");
    WebStatus other = status;
    other.browsers[0].permissions.files = false;
    expect(!sameWebStatus(status, other), "a changed permission is a change");
    expect(!sameWebStatus(status, WebStatus::disabled()), "an enabled server differs from the disabled one");

    const WebStatus empty = WebStatus::parse("");
    expect(!empty.enabled && empty.browsers.empty(), "empty text is the disabled state");
    const WebStatus broken = WebStatus::parse("{not json");
    expect(!broken.enabled && broken.browsers.empty(), "broken text is the disabled state");
    const WebStatus unicode = WebStatus::parse(R"({"enabled":true,"hostname":"nexus-\u0442\u0435\u0441\u0442.local"})");
    expect(unicode.hostname == "nexus-\xd1\x82\xd0\xb5\xd1\x81\xd1\x82.local", "unicode escapes are decoded");

    expect(allWebPermissions().size() == 9, "there are nine permissions");
    expect(std::string(webPermissionKey(WebPermission::DeviceInfo)) == "device-info", "device-info key");
    expect(std::string(webPermissionKey(WebPermission::Files)) == "files", "files key");
    expect(std::string(webPermissionKey(WebPermission::Clipboard)) == "clipboard", "clipboard key");
    expect(std::string(webPermissionKey(WebPermission::Screen)) == "screen", "screen key");
    expect(std::string(webPermissionKey(WebPermission::RemoteInput)) == "remote-input", "remote-input key");
    expect(std::string(webPermissionKey(WebPermission::Media)) == "media", "media key");
    expect(std::string(webPermissionKey(WebPermission::Notifications)) == "notifications", "notifications key");
    expect(std::string(webPermissionKey(WebPermission::DeviceControl)) == "device-control", "device-control key");
    for (const WebPermission permission : allWebPermissions()) {
        expect(std::string(webPermissionTitle(permission)).size() > 0, "every permission has a title");
    }
    WebPermissions permissions;
    expect(permissions.deviceInfo && !permissions.files && !permissions.remoteInput, "device info starts on and the rest off");
    expect(webPermissionAllows(webPermissionWith(permissions, WebPermission::Files, true), WebPermission::Files), "a permission can be granted");
    expect(!webPermissionAllows(webPermissionWith(permissions, WebPermission::DeviceInfo, false), WebPermission::DeviceInfo), "a permission can be removed");
    expect(!webPermissionAllows(webPermissionWith(permissions, WebPermission::Files, true), WebPermission::Screen), "granting one leaves the others off");

    expect(webCodeRemaining(1300, 1000) == 300, "the code time left is counted");
    expect(webCodeRemaining(1000, 1000) == 0 && webCodeRemaining(900, 1000) == 0, "a due code has no time left");
    expect(webCodeRemaining(1000 + 200000, 1000) == 86400, "the time left is capped at a day");
    expect(webRemainingText(299) == "4:59", "the expiry note shows minutes and seconds");
    expect(webRemainingText(5) == "0:05", "seconds have a leading zero");
    expect(webRemainingText(0) == "0:00" && webRemainingText(-1) == "0:00", "no time left shows zero");

    std::cout << "web tests passed\n";
    return 0;
}
