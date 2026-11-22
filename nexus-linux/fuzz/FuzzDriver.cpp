// A stand-in for libFuzzer where it is not there (GCC, Apple clang): runs the target on each file given, or on
// seeded random inputs. CTest runs it this way on every build, so the targets keep compiling and stay clean.
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <iterator>
#include <random>
#include <vector>

extern "C" int LLVMFuzzerTestOneInput(const std::uint8_t* data, std::size_t size);

int main(int argc, char** argv) {
    if (argc > 1) {
        for (int index = 1; index < argc; ++index) {
            std::ifstream file(argv[index], std::ios::binary);
            const std::vector<std::uint8_t> bytes((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
            LLVMFuzzerTestOneInput(bytes.data(), bytes.size());
        }
        return 0;
    }
    const char* runs = std::getenv("NEXUS_FUZZ_RUNS");
    const long count = runs != nullptr ? std::atol(runs) : 20000;
    std::mt19937_64 random(0x4E585553);
    std::vector<std::uint8_t> input;
    for (long run = 0; run < count; ++run) {
        input.resize(random() % 4096);
        for (auto& byte : input) byte = static_cast<std::uint8_t>(random());
        LLVMFuzzerTestOneInput(input.data(), input.size());
    }
    std::cout << count << " random inputs, no crash\n";
    return 0;
}
