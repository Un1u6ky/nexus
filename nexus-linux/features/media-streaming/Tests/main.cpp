#include "SoundBuffer.hpp"

#include <cmath>
#include <cstdlib>
#include <iostream>
#include <vector>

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
    SoundBuffer buffer(48000, 2);
    expect(buffer.reserve() == 7680 && buffer.limit() == 38400, "80 ms of reserve and 400 ms at most, in samples");
    std::vector<std::int16_t> out(960);
    std::vector<std::int16_t> block(960, 7);
    buffer.push(block.data(), block.size());
    expect(buffer.pop(out.data(), out.size()) == 0 && out[0] == 0, "silence until the reserve is there");
    for (int index = 0; index < 8; ++index) buffer.push(block.data(), block.size());
    expect(buffer.pop(out.data(), out.size()) == 960 && out[0] == 7 && out[959] == 7, "then the sound plays");
    while (buffer.size() > 0) buffer.pop(out.data(), out.size());
    expect(buffer.pop(out.data(), out.size()) == 0, "a dry buffer gives silence");
    buffer.push(block.data(), block.size());
    expect(buffer.pop(out.data(), out.size()) == 0, "and waits for the reserve again");

    std::vector<std::int16_t> lot(60000, 3);
    buffer.push(lot.data(), lot.size());
    expect(buffer.size() == buffer.reserve(), "a phone that ran far ahead is cut back to the reserve");
    buffer.reset();
    expect(buffer.size() == 0, "reset empties it");

    std::vector<std::int16_t> silence(480, 0);
    expect(soundLevel(silence.data(), silence.size()) == 0, "silence is 0");
    std::vector<std::int16_t> loud(480, 32767);
    expect(std::fabs(soundLevel(loud.data(), loud.size()) - 1.0) < 0.001, "full scale is 1");
    std::cout << "media-streaming tests passed\n";
    return 0;
}
