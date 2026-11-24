#include "VolumeStep.hpp"

#include <clocale>
#include <cmath>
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
    expect(std::fabs(nextVolume(0.5, true) - 0.5625) < 1e-9, "one step up is a sixteenth");
    expect(std::fabs(nextVolume(0.5, false) - 0.4375) < 1e-9, "one step down is a sixteenth");
    expect(nextVolume(1.0, true) == 1.0, "the top stays the top");
    expect(nextVolume(0.0, false) == 0.0, "the bottom stays the bottom");
    expect(std::fabs(nextVolume(0.53, true) - 0.5625) < 1e-9, "a level between steps snaps to the grid first");

    const auto plain = parseVolume("Volume: 0.45\n");
    expect(plain && std::fabs(plain->volume - 0.45) < 1e-9 && !plain->muted, "a plain reading");
    const auto muted = parseVolume("Volume: 0.30 [MUTED]\n");
    expect(muted && muted->muted && std::fabs(muted->volume - 0.30) < 1e-9, "a muted reading");
    const auto loud = parseVolume("Volume: 1.50");
    expect(loud && loud->volume == 1.0, "above full scale reads as full");
    expect(!parseVolume("no sink"), "no number is no reading");
    // Nexus runs in the system locale. With a decimal comma the reading must stay the same.
    for (const char* name : {"ru_RU.UTF-8", "de_DE.UTF-8", "fr_FR.UTF-8"}) {
        if (std::setlocale(LC_NUMERIC, name) != nullptr) {
            const auto comma = parseVolume("Volume: 0.45\n");
            expect(comma && std::fabs(comma->volume - 0.45) < 1e-9, "a reading in a decimal-comma locale");
            break;
        }
    }
    std::setlocale(LC_NUMERIC, "C");

    expect(controlActionName("display-sleep") == "Display off", "an action has a name");
    expect(controlActionName("shutdown") == "Shut down", "shutting down has a name");
    std::cout << "device-control tests passed\n";
    return 0;
}
