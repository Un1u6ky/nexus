#include "DisplaySize.hpp"
#include "WaylandSession.hpp"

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
    DisplaySize size;
    expect(virtualDisplaySize(2560, 1440, size) && size.width == 2560 && size.height == 1440, "a screen keeps its size");
    expect(virtualDisplaySize(3025, 1965, size) && size.width == 3024 && size.height == 1964, "odd numbers become even");
    expect(virtualDisplaySize(5120, 2880, size) && size.width == 3840 && size.height == 2160, "a larger screen is scaled to fit 3840×2160");
    expect(virtualDisplaySize(5120, 1440, size) && size.width == 3840 && size.height == 1080, "and keeps its shape");
    expect(!virtualDisplaySize(320, 240, size), "a tiny screen is no monitor");
    expect(virtualDisplayRate(144) == 120 && virtualDisplayRate(120) == 120 && virtualDisplayRate(75) == 60 && virtualDisplayRate(0) == 60, "the rate is 60 or 120");
    const std::vector<std::string> ubuntu = {"ubuntu", "ubuntu-wayland"};
    expect(waylandSessionFor("ubuntu", ubuntu) == "ubuntu-wayland", "Ubuntu asks for its Wayland session");
    expect(waylandSessionFor("ubuntu-wayland", ubuntu) == "ubuntu-wayland", "a Wayland session stays");
    expect(waylandSessionFor("", ubuntu) == "ubuntu-wayland", "no saved session takes Ubuntu on Wayland");
    expect(waylandSessionFor("gnome-xorg", {"gnome"}) == "gnome", "GNOME on Xorg goes to plain GNOME");
    expect(waylandSessionFor("plasma", {"plasmawayland"}).empty(), "another desktop gets nothing");
    std::cout << "virtual-display tests passed\n";
    return 0;
}
