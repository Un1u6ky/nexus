#pragma once

#include "DeviceList.hpp"

#include "nexus.h"

#include <cstdint>
#include <mutex>
#include <string>
#include <vector>

struct NexusCore;
struct NexusEvent;

namespace nexus {

using EventCallback = void (*)(const NexusEvent* event, void* user);

class Core {
public:
    Core(const std::string& dataDir, const std::string& name, const std::string& saveDir);
    ~Core();

    Core(const Core&) = delete;
    Core& operator=(const Core&) = delete;

    bool ok() const;
    void setCallback(EventCallback callback, void* user);
    bool start();
    std::string identityText();
    std::string trustedText();
    std::vector<Device> discover();
    bool sendFile(const std::string& id, const std::string& path);
    bool decidePairing(const std::string& id, bool accept);
    bool decideTransfer(const std::string& id, bool accept);
    bool cancelTransfer(const std::string& id);
    bool rename(const std::string& name);
    bool setSaveDir(const std::string& path);
    bool setCapabilities(const std::string& names);
    bool connectDevice(const std::string& id);
    bool connectHost(const std::string& host, int port);
    bool removeTrust(const std::string& id);
    bool block(const std::string& id);
    // The last error. Threads that send in the background set it too, so it is a copy taken under a lock.
    std::string error() const;

    // The other feature folders call the C ABI themselves through these two.
    NexusCore* raw() const;
    bool check(NexusResult result);

private:
    NexusCore* core_ = nullptr;
    mutable std::mutex errorLock_;
    std::string error_;

    void setError(std::string text);
};

}
