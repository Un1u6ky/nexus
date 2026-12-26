#pragma once

#include <map>
#include <mutex>
#include <set>
#include <string>

namespace nexus {

// What this computer lets one confirmed device do, set on the device's page. Everything is on until turned
// off, so only the devices turned off are kept, as on the Mac and Windows: {"clipboard": ["<id>", …], …}.
// This computer checks it on its own side: a device that is off gets no clipboard from here, and its
// clipboard, remote commands, notifications, links, and pointer are dropped here. Safe from any thread.
class DevicePermissions {
public:
    enum class Kind {
        Clipboard,
        Remote,
        Notifications,
        Calls,
        Messages,
        // A computer's links open in the browser here; off, they go to the clipboard.
        Links,
        // The shared pointer goes to the computer and comes from it.
        Pointer,
    };

    bool allows(Kind kind, const std::string& id) const;
    void set(Kind kind, const std::string& id, bool allowed);
    // A removed or blocked device starts again with everything on.
    void forget(const std::string& id);

    std::string serialize() const;
    // Unknown kinds and broken text are skipped; ids are kept lower case.
    static DevicePermissions parse(const std::string& json);

    DevicePermissions() = default;
    DevicePermissions(const DevicePermissions& other);
    DevicePermissions& operator=(const DevicePermissions& other);

private:
    mutable std::mutex lock_;
    std::map<Kind, std::set<std::string>> off_;
};

const char* permissionKey(DevicePermissions::Kind kind);

}
