namespace Nexus.App;

/// When the main window opens with the launch animation, and where that animation is at a given moment.
/// It matches the Mac, the iPhone, and Android: background, logo, light pulse, name with a bar, then the app.
///
/// The animation plays once, when a launch by hand shows the window: the first launch, and a launch after Nexus
/// was quit. A sign-in launch (`--tray`), a launch that only sends files, opening a Nexus that already runs, and
/// a window coming back from the tray or the taskbar open straight onto the app.
public sealed class LaunchSplash
{
    /// The five steps of the animation, as in the concept.
    public enum Step
    {
        Background,
        Logo,
        Pulse,
        Text,
        App,
    }

    /// When each step starts, in seconds from the start of the animation.
    public const double LogoStart = 0.2;
    public const double PulseStart = 0.5;
    public const double TextStart = 0.7;
    public const double AppStart = 0.9;

    /// The progress bar is full here, and the animation fades into the app.
    public const double Duration = 1.0;

    /// How long the animation takes to fade into the app.
    public const double Fade = 0.3;

    /// With animations turned off in Windows the finished picture stays this long, then fades.
    public const double StillHold = 0.4;

    public bool Used { get; private set; }

    /// Whether the window that shows now gets the animation, without using it up.
    public bool Due(bool trayLaunch, bool sendLaunch) => !Used && !trayLaunch && !sendLaunch;

    /// Whether the window that shows now gets the animation. Only the first window of a launch asks, so any later one gets no.
    public bool Take(bool trayLaunch, bool sendLaunch)
    {
        var due = Due(trayLaunch, sendLaunch);
        Used = true;
        return due;
    }

    public static Step At(double time) =>
        time < LogoStart ? Step.Background
        : time < PulseStart ? Step.Logo
        : time < TextStart ? Step.Pulse
        : time < AppStart ? Step.Text
        : Step.App;

    /// How far <paramref name="time"/> is through from…to, from 0 to 1, eased out so a step settles softly.
    public static double Progress(double time, double from, double to)
    {
        if (to <= from)
        {
            return time >= to ? 1 : 0;
        }

        var linear = Math.Clamp((time - from) / (to - from), 0, 1);
        return 1 - Math.Pow(1 - linear, 3);
    }
}
