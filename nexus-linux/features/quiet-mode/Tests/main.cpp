#include "QuietRules.hpp"
#include "QuietBluetooth.hpp"
#include <numeric>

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
    QuietKey key{};
    QuietNonce nonce{};
    std::array<std::uint8_t, 16> presence{};
    std::iota(key.begin(), key.end(), 0);
    std::iota(nonce.begin(), nonce.end(), 0);
    std::iota(presence.begin(), presence.end(), 0);
    const auto packet = sealQuiet(presence, {true, 1699999999}, 1700000000, key, nonce);
    const auto incoming = openQuiet(packet, 1700000060, key);
    expect(incoming && incoming->on && incoming->since == 1699999999, "iOS state at freshness boundary");
    expect(!openQuiet(packet, 1700000061, key), "expired state");
    auto modified = packet;
    modified[4] ^= 1;
    expect(!openQuiet(modified, 1700000000, key), "modified presence");
    std::string hex;
    for (auto byte : packet) {
        hex += "0123456789abcdef"[byte >> 4];
        hex += "0123456789abcdef"[byte & 15];
    }
    expect(hex == "4e585131000102030405060708090a0b0c0d0e0f000102030405060708090a0b4702d61ba0b6331b8c41978bb18c2b9d7cd68734f07b5f7c3867e5851d6900b20110aefcafc1129874a47fed88872838ee59608d5ad6a3da3f972a1918e3f5eef03cc67ad3d126611c54aa6eef8f0ee8388ac96276635368fdfd9ecc78f0b98dcbf859e6a441c81a9e1c3e651207b2073538475299a7fbd6f2d6d3", "Bluetooth matches Apple and Windows");
    expect(quietTakes({false, 10}, {true, 20}), "a newer change on the other device is taken");
    expect(quietTakes({false, 10}, {true, 10}), "active mode wins a simultaneous change");
    expect(!quietTakes({true, 10}, {false, 10}), "a simultaneous off does not override on");
    expect(!quietTakes({false, 30}, {true, 20}), "an older change loses to this device's own");
    expect(!quietTakes({true, 10}, {true, 99}), "the same state changes nothing");

    expect(quietFromBanners("false\n") == true, "no banners means quiet");
    expect(quietFromBanners("show-banners: true\n") == false, "banners mean not quiet");
    expect(!quietFromBanners(""), "no answer is no reading");
    std::cout << "quiet-mode tests passed\n";
    return 0;
}
