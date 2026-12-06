#include "PinchSpan.hpp"
#include "TrackpadGesture.hpp"
#include "TrackpadMotion.hpp"

#include <cstdlib>
#include <iostream>
#include <utility>
#include <vector>

using nexus::TrackpadGesture;
using Key = nexus::TrackpadKey;
using Event = std::pair<Key, bool>;

void expect(bool condition, const char* message) {
    if (!condition) {
        std::cerr << message << '\n';
        std::exit(1);
    }
}

void motionPreservesDistanceAndClearsBeforeOtherInput() {
    nexus::TrackpadMotion motion;
    motion.add(12, -6);
    motion.add(4, -2);
    for (int step = 0; step < 4; ++step) {
        const auto delta = motion.step();
        expect(delta.x == 4 && delta.y == -2, "one quarter of the accumulated movement per step");
    }
    expect(!motion.pending(), "motion stops after the fourth step");

    motion.add(8, 4);
    motion.step();
    motion.add(3, -6);
    const auto next = motion.step();
    expect(next.x == 3 && next.y == -1, "an early delta shares the steps already scheduled");

    const auto rest = motion.finish();
    expect(rest.x == 6 && rest.y == -2, "flush the remaining delta before a click");
    expect(!motion.pending(), "nothing remains after a click or cancellation");
    const auto after = motion.step();
    expect(after.x == 0 && after.y == 0, "no delayed movement after a click or cancellation");
}

int main() {
    motionPreservesDistanceAndClearsBeforeOtherInput();
    std::vector<Event> keys;
    TrackpadGesture gesture([&](Key key, bool down) { keys.emplace_back(key, down); });

    gesture.switchWorkspace(nexus::WorkspaceKeys::Gnome, false);
    gesture.switchWorkspace(nexus::WorkspaceKeys::Gnome, true);
    expect(keys == std::vector<Event>{{Key::Meta, true}, {Key::PageDown, true}, {Key::PageDown, false}, {Key::Meta, false},
        {Key::Meta, true}, {Key::PageUp, true}, {Key::PageUp, false}, {Key::Meta, false}},
        "GNOME switches right and left with Super and Page Down or Page Up");

    keys.clear();
    gesture.switchWorkspace(nexus::WorkspaceKeys::Plasma, false);
    gesture.switchWorkspace(nexus::WorkspaceKeys::Plasma, true);
    expect(keys == std::vector<Event>{{Key::Meta, true}, {Key::Control, true}, {Key::Right, true},
        {Key::Right, false}, {Key::Control, false}, {Key::Meta, false}, {Key::Meta, true},
        {Key::Control, true}, {Key::Left, true}, {Key::Left, false}, {Key::Control, false}, {Key::Meta, false}},
        "Plasma switches right and left with Meta, Control and an arrow");

    nexus::PinchSpan span;
    expect(span.update(1.05) == 0, "a tiny pinch does not create contacts that might tap");
    expect(span.update(1.05) == 2646, "outward deltas increase the distance between the contacts");
    expect(span.update(0.9) == 2381, "an established pinch can cross its starting distance");
    expect(span.update(2) == 4000, "contacts stay inside the touchpad when spreading");
    expect(span.update(0.5) == 2000, "reversing at the edge responds immediately");
}
