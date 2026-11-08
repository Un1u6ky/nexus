using Nexus.MediaControl;
using Nexus.Protocol;
using Xunit;

namespace Nexus.MediaControl.Tests;

public class MediaControlTests
{
    [Fact]
    public void KeysAreTheWindowsMediaKeys()
    {
        Assert.Equal((byte)0xB3, MediaKeys.Key("play-pause"));
        Assert.Equal((byte)0xB0, MediaKeys.Key("next"));
        Assert.Equal((byte)0xB1, MediaKeys.Key("previous"));
    }

    [Fact]
    public void EveryMediaActionHasAKey()
    {
        foreach (var action in ControlCommand.MediaActions)
        {
            Assert.NotNull(MediaKeys.Key(action));
        }
    }

    [Fact]
    public void UnknownKeyIsRefused() => Assert.NotNull(MediaKeys.Press("eject"));
}
