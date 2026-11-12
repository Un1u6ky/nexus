#include "QuietRules.hpp"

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
    expect(quietTakes({false, 10}, {true, 20}), "a newer change on the other device is taken");
    expect(quietTakes({false, 10}, {true, 10}), "the same moment is taken too");
    expect(!quietTakes({false, 30}, {true, 20}), "an older change loses to this device's own");
    expect(!quietTakes({true, 10}, {true, 99}), "the same state changes nothing");

    expect(quietFromBanners("false\n") == true, "no banners means quiet");
    expect(quietFromBanners("show-banners: true\n") == false, "banners mean not quiet");
    expect(!quietFromBanners(""), "no answer is no reading");
    std::cout << "quiet-mode tests passed\n";
    return 0;
}
