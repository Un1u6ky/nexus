#pragma once

#include <cstdint>

namespace nexus {

// BT.709 limited range, the numbers the GPU shader uses: rgb in 0…1, out in 0…255.
void bt709Limited(double r, double g, double b, double& y, double& cb, double& cr);

// The DRM fourcc of a PipeWire (SPA) 32-bit video format, by the number spa/param/video/raw.h
// gives it; 0 when it has none.
std::uint32_t drmFourcc(std::uint32_t spaFormat);

// The frame rate the stream asks GNOME for. GNOME 46 to 48 drop a picture that comes sooner than
// one interval of this limit after the last one, and on NVIDIA the times jitter by tens of
// microseconds, so a limit of exactly the rate lost about a third of the pictures. The limit is
// twice the rate; the stream keeps the pictures that are due. A monitor that exists cannot go
// above its own refresh rate. A virtual monitor takes its refresh rate from this limit, and only
// from a single value: a range made GNOME pick 60 Hz. It is made at twice the rate (240 Hz for
// 120), which brought about 100 pictures a second where 120 Hz brought about 50.
struct StreamRate {
    int preferred = 0;
    int min = 0;
    int max = 0;
};
StreamRate streamRate(int fps, bool virtualMonitor);

}
