#pragma once

#include <memory>
#include <string>

namespace nexus {

// Routes the call audio of one HFP phone between its PipeWire Bluetooth node and the
// computer's default speaker and microphone. It runs on its own PipeWire event loop;
// start() and stop() are called from the window thread.
class HeadsetAudio {
public:
    HeadsetAudio();
    ~HeadsetAudio();

    HeadsetAudio(const HeadsetAudio&) = delete;
    HeadsetAudio& operator=(const HeadsetAudio&) = delete;

    // Address is the Bluetooth address of the phone ("AA:BB:CC:DD:EE:FF").
    void start(const std::string& address);
    void stop();
    bool running() const;
    bool failed() const;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}
