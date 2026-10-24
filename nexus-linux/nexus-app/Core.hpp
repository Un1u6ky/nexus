#pragma once

#include "DeviceList.hpp"

#include "nexus.h"

#include <cstdint>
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
    const std::string& error() const;

private:
    bool check(NexusResult result);

    NexusCore* core_ = nullptr;
    std::string error_;
};

}
