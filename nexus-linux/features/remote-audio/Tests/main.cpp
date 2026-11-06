#include "MicrophoneLevel.hpp"

#include <cmath>
#include <cstdlib>
#include <iostream>
#include <vector>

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
    std::vector<std::int16_t> silence(480, 0);
    expect(nexus::microphoneLevel(silence.data(), silence.size()) == 0, "silence is 0");
    std::vector<std::int16_t> loud(480, 32767);
    expect(nexus::microphoneLevel(loud.data(), loud.size()) == 1, "full scale is 1");
    std::vector<std::int16_t> quarter(480);
    for (std::size_t index = 0; index < quarter.size(); ++index) quarter[index] = index % 2 ? 4096 : -4096;
    expect(std::fabs(nexus::microphoneLevel(quarter.data(), quarter.size()) - 0.5) < 0.01, "an eighth of full scale reads 0.5");

    nexus::PcmRing ring;
    std::vector<std::int16_t> out(960);
    std::vector<std::int16_t> block(960, 100);
    ring.push(block.data(), block.size());
    expect(ring.pop(out.data(), out.size()) == 0 && out[0] == 0, "waits for 60 ms before playing");
    ring.push(block.data(), block.size());
    ring.push(block.data(), block.size());
    expect(ring.pop(out.data(), out.size()) == 960 && out[0] == 100, "plays once 60 ms are there");
    std::vector<std::int16_t> lot(30000, 1);
    ring.push(lot.data(), lot.size());
    expect(ring.size() == nexus::PcmRing::kLimit, "keeps at most 0.5 s");
    ring.reset();
    expect(ring.size() == 0, "reset empties");
    std::cout << checks << " checks passed\n";
    return 0;
}
