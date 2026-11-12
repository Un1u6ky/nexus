#include "AnnexB.hpp"

#include <cmath>
#include <cstdlib>
#include <iostream>

namespace {

int checks = 0;

void expect(bool value, const char* what) {
    ++checks;
    if (!value) {
        std::cerr << "FAILED: " << what << "\n";
        std::exit(1);
    }
}

}

int main() {
    const std::uint8_t frame[] = {0, 0, 0, 1, 0x67, 0x42, 0, 0, 0, 1, 0x68, 0xce, 0, 0, 1, 0x65, 0x88, 0x00};
    const auto units = nexus::annexBUnits(frame, sizeof frame);
    expect(units.size() == 3, "SPS, PPS, IDR");
    expect(nexus::h264Kind(units[0]) == 7 && nexus::h264Kind(units[1]) == 8 && nexus::h264Kind(units[2]) == 5, "unit kinds");
    expect(units[2].size() == 3 && units[2][2] == 0, "a trailing zero stays in its unit");

    nexus::FramePacer pacer;
    const double first = pacer.due(1000, 0);
    const double second = pacer.due(1000, 16.7);
    expect(std::fabs(first - 1040) < 0.01, "start delay 40 ms");
    expect(second - first > 16 && second - first < 17, "frames arriving together are shown one frame apart");
    const double late = pacer.due(1200, 33.4);
    expect(late == 1200, "a late frame shows at once");
    const double after = pacer.due(1216.7, 50.1);
    expect(after >= 1216.7, "the delay grew");
    nexus::FramePacer slow;
    slow.due(0, 0);
    expect(slow.due(0, 500) <= nexus::FramePacer::kMaxDelayMs, "the ceiling holds");
    nexus::FramePacer restart;
    restart.due(0, 100000);
    expect(std::fabs(restart.due(10, 0) - 50) < 0.01, "a restart re-anchors");
    // A late start (keyframe, decoder catching up) does not keep the picture behind for long.
    nexus::FramePacer start;
    start.due(0, 0);
    start.due(190, 16.7);
    double wait = 0;
    for (int frame = 2; frame < 32; ++frame) {
        const double now = frame * 16.7 + 5;
        wait = start.due(now, frame * 16.7) - now;
    }
    expect(wait < nexus::FramePacer::kStartDelayMs + 5, "the start lag is gone within half a second");

    const auto fit = nexus::letterbox(1080, 1920, 1920, 1080);
    expect(fit.height == 1080 && fit.width == 606 && fit.x == 656 && fit.y == 0, "portrait in landscape");
    std::cout << checks << " checks passed\n";
    return 0;
}
