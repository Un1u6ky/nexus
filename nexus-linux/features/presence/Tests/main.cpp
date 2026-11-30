#include "PresenceRule.hpp"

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
    expect(presenceState(true, 0) == "locked", "a locked screen wins over everything");
    expect(presenceState(false, 299) == "active" && presenceState(false, 300) == "idle", "idle after five minutes");
    expect(presenceLabel("background") == "In background" && presenceLabel("locked") == "Locked", "the words for the states");
    expect(presenceLabel("asleep").empty(), "an unknown state has no word");
    expect(presenceAnswers(std::nullopt, 1000), "a device never told hears this computer's state back");
    expect(!presenceAnswers(1000, 1005), "an answer right after a send is not answered again");
    expect(presenceAnswers(1000, 1031), "after half a minute the state goes back again");

    AwayWatch watch;
    expect(!watch.shouldLock(100, 600, false), "a phone that was never heard does not lock the PC");
    watch.heard(-60, 100);
    expect(!watch.shouldLock(130, 600, false), "30 seconds of silence are not enough");
    expect(watch.shouldLock(145, 600, false), "45 seconds of silence lock the PC");
    expect(!watch.shouldLock(145, 10, false), "not while someone is using the PC");
    expect(!watch.shouldLock(145, 600, true), "not when it is locked already");
    watch.locked();
    expect(!watch.shouldLock(500, 600, false), "it locks once, then waits for the phone");
    expect(watch.lastHeard() == 100 && !watch.signal(500), "the last time stays, the signal goes");
    watch.heard(-60, 600);
    expect(!watch.shouldLock(610, 600, false), "the phone is back");

    AwayWatch far;
    far.heard(-95, 0);
    for (int second = 1; second <= 24; ++second) {
        far.heard(-95, second);
    }
    expect(!far.shouldLock(24, 600, false), "weak for 24 seconds");
    far.heard(-95, 25);
    expect(far.shouldLock(25, 600, false), "weak for 25 seconds locks the PC");
    for (int second = 26; second < 40; ++second) {
        far.heard(-55, second);
    }
    expect(!far.shouldLock(40, 600, false), "a strong signal again clears it");
    far.reset();
    expect(!far.lastHeard() && !far.shouldLock(1000, 600, false), "reset forgets the phone");

    AwayWatch linked;
    linked.connected(0);
    expect(!linked.signal(0), "a connection alone has no signal to show");
    linked.connected(40);
    expect(!linked.shouldLock(60, 600, false), "a held connection keeps the phone near");
    expect(linked.shouldLock(85, 600, false), "once the connection is gone, 45 seconds of silence lock the PC");
    linked.heard(-70, 100);
    expect(linked.signal(105) && static_cast<int>(*linked.signal(105)) == -70, "a heard signal shows");
    expect(!linked.signal(111), "an old signal no longer shows");
    linked.heard(-50, 200);
    expect(static_cast<int>(*linked.signal(200)) == -50, "after a pause the average starts again");
    far.reset();
    expect(!far.lastHeard() && !far.shouldLock(1000, 600, false), "reset forgets the phone");
    std::cout << "presence tests passed\n";
    return 0;
}
