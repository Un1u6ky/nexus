#include "MediaKeys.hpp"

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
    expect(mprisMethod("play-pause") == "PlayPause", "play-pause");
    expect(mprisMethod("next") == "Next", "next");
    expect(mprisMethod("previous") == "Previous", "previous");
    expect(!mprisMethod("eject"), "an unknown key has no method");

    expect(!pickPlayer({}), "no player, no target");
    expect(pickPlayer({{"a", "Stopped"}, {"b", "Paused"}, {"c", "Playing"}}) == "c", "the playing one wins");
    expect(pickPlayer({{"a", "Stopped"}, {"b", "Paused"}}) == "b", "then a paused one");
    expect(pickPlayer({{"a", "Stopped"}, {"b", "Stopped"}}) == "a", "then the first");
    std::cout << "media-control tests passed\n";
    return 0;
}
