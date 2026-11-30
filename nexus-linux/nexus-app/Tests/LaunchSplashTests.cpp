// When the launch animation plays, and its steps, as on the Mac and Windows.
#include "LaunchSplash.hpp"

#include <cmath>
#include <cstdlib>
#include <iostream>

using namespace nexus;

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
    LaunchSplash first;
    expect(first.due(false, false), "a launch by hand is due");
    expect(first.take(false, false), "the first window of a launch by hand plays it");
    expect(!first.take(false, false), "a later window of the same launch does not");

    LaunchSplash signIn;
    expect(!signIn.take(true, false), "a sign-in launch stays in the tray without it");
    expect(!signIn.take(false, false), "and the window from the tray later opens straight onto the app");

    LaunchSplash share;
    expect(!share.take(false, true), "a launch that only shares files does not play it");

    expect(LaunchSplash::at(0) == LaunchSplash::Step::Background && LaunchSplash::at(0.25) == LaunchSplash::Step::Logo, "background, then the logo");
    expect(LaunchSplash::at(0.55) == LaunchSplash::Step::Pulse && LaunchSplash::at(0.75) == LaunchSplash::Step::Text, "the pulse, then the name");
    expect(LaunchSplash::at(0.95) == LaunchSplash::Step::App && LaunchSplash::at(5) == LaunchSplash::Step::App, "then the app");
    expect(LaunchSplash::progress(0.1, 0.2, 0.5) == 0 && LaunchSplash::progress(0.6, 0.2, 0.5) == 1, "before and after a step");
    const double middle = LaunchSplash::progress(0.35, 0.2, 0.5);
    expect(middle > 0.5 && middle < 1, "eased out: past half way at half the time");
    expect(LaunchSplash::progress(1, 1, 1) == 1 && LaunchSplash::progress(0.9, 1, 1) == 0, "an empty step is a jump");

    std::cout << checks << " checks passed\n";
    return 0;
}
