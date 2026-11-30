#pragma once

namespace nexus {

// When the main window opens with the launch animation, and where that animation is at a given moment.
// It matches the Mac, Windows, the iPhone, and Android: background, logo, light pulse, name with a bar, then the app.
//
// The animation plays once, when a launch by hand shows the window: the first launch, and a launch after Nexus
// was quit. A sign-in launch (--hidden from autostart), a launch that only shares files, a restart after the
// language changed, opening a Nexus that already runs, and a window coming back from the tray open straight
// onto the app.
class LaunchSplash {
public:
    enum class Step { Background, Logo, Pulse, Text, App };

    // When each step starts, in seconds from the start of the animation.
    static constexpr double kLogoStart = 0.2;
    static constexpr double kPulseStart = 0.5;
    static constexpr double kTextStart = 0.7;
    static constexpr double kAppStart = 0.9;
    // The bar is full here, and the animation fades into the app.
    static constexpr double kDuration = 1.0;
    static constexpr double kFade = 0.3;
    // With animations turned off in GNOME the finished picture stays this long, then fades.
    static constexpr double kStillHold = 0.4;

    bool used() const { return used_; }
    // Whether the window that shows now gets the animation, without using it up.
    bool due(bool hiddenLaunch, bool quietLaunch) const { return !used_ && !hiddenLaunch && !quietLaunch; }
    // Whether the window that shows now gets the animation. Only the first window of a launch asks.
    bool take(bool hiddenLaunch, bool quietLaunch);

    static Step at(double time);
    // How far `time` is through from…to, 0 to 1, eased out so a step settles softly.
    static double progress(double time, double from, double to);

private:
    bool used_ = false;
};

}
