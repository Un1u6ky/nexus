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

/// Route and measured quality for one device, from the core's snapshot.
struct Quality {
    int route = 0;
    bool direct = false;
    bool lan = false;
    bool bluetooth = false;
    bool online = false;
    bool session = false;
    int rttMs = -1;
    int resumes = 0;
    int resumeFailures = 0;
};

using EventCallback = void (*)(const NexusEvent* event, void* user);

class Core {
public:
    Core(const std::string& dataDir, const std::string& name, const std::string& saveDir);
    ~Core();

    Core(const Core&) = delete;
    Core& operator=(const Core&) = delete;

    bool ok() const;
    void setCallback(EventCallback callback, void* user);
    void setWebPolicy(NexusWebPolicyCall callback, void* user);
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
    bool quality(const std::string& id, Quality* out);
    bool measureQuality(const std::string& id, Quality* out);
    bool removeTrust(const std::string& id);
    bool block(const std::string& id);
    // Nexus Web: the local browser server the core owns. Ports 0 keep the saved or default port.
    bool webStart(unsigned short httpsPort, unsigned short bootstrapPort, bool advertise);
    bool webAutostart();
    bool webStop();
    std::string webStatus();
    std::string webRotateCode();
    bool webSetPermission(const std::string& id, const std::string& name, bool allowed);
    bool webDisconnect(const std::string& id);
    bool webRevoke(const std::string& id);
    bool webStopBrowserMedia();
    bool webScreenFrame(const std::uint8_t* data, std::size_t size, std::uint64_t timestampUs, bool keyframe, std::uint16_t width, std::uint16_t height, std::uint16_t fps);
    bool webSoundAudio(std::uint64_t timestampUs, const std::uint8_t* data, std::size_t size);
    bool webReportError(const std::string& code, const std::string& message);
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
