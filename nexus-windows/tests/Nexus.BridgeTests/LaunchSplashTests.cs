using Nexus.App;
using Xunit;

namespace Nexus.BridgeTests;

public class LaunchSplashTests
{
    [Fact]
    public void OnlyTheFirstWindowOfALaunchByHandGetsTheAnimation()
    {
        var splash = new LaunchSplash();
        Assert.True(splash.Due(trayLaunch: false, sendLaunch: false));
        Assert.True(splash.Take(trayLaunch: false, sendLaunch: false));
        Assert.False(splash.Take(trayLaunch: false, sendLaunch: false));
        Assert.False(new LaunchSplash().Take(trayLaunch: true, sendLaunch: false));
        Assert.False(new LaunchSplash().Take(trayLaunch: false, sendLaunch: true));
        var signIn = new LaunchSplash();
        Assert.False(signIn.Take(trayLaunch: true, sendLaunch: false));
        Assert.False(signIn.Take(trayLaunch: false, sendLaunch: false));
    }

    [Fact]
    public void TheStepsFollowTheConcept()
    {
        Assert.Equal(LaunchSplash.Step.Background, LaunchSplash.At(0.1));
        Assert.Equal(LaunchSplash.Step.Logo, LaunchSplash.At(0.3));
        Assert.Equal(LaunchSplash.Step.Pulse, LaunchSplash.At(0.6));
        Assert.Equal(LaunchSplash.Step.Text, LaunchSplash.At(0.8));
        Assert.Equal(LaunchSplash.Step.App, LaunchSplash.At(1.0));
        Assert.Equal(0, LaunchSplash.Progress(0.1, 0.2, 0.5));
        Assert.Equal(1, LaunchSplash.Progress(0.6, 0.2, 0.5));
        Assert.InRange(LaunchSplash.Progress(0.35, 0.2, 0.5), 0.8, 0.9);
        Assert.Equal(1, LaunchSplash.Progress(1, 1, 1));
    }
}
