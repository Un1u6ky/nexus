using Nexus.DeviceControl;
using Nexus.Protocol;
using Xunit;

namespace Nexus.DeviceControl.Tests;

public class DeviceControlTests
{
    [Fact]
    public void OneStepIsASixteenth() => Assert.Equal(9.0 / 16, VolumeStep.Next(0.5, true));

    [Fact]
    public void VolumeStaysBetweenZeroAndOne()
    {
        Assert.Equal(0, VolumeStep.Next(0, false));
        Assert.Equal(1, VolumeStep.Next(1, true));
    }

    [Fact]
    public void StateOffersDeviceAndMediaActions()
    {
        var state = PcControl.State();
        Assert.Contains("lock", state.Actions);
        Assert.Contains("play-pause", state.Actions);
        Assert.True(state.Volume is null or >= 0 and <= 1);
    }

    [Fact]
    public void OutOfRangeVolumeIsClamped() => Assert.Equal(1, ControlState.Make(3, null, Array.Empty<string>()).Volume);

    [Fact]
    public void UnknownCommandIsRefused() => Assert.NotNull(PcControl.Run(new ControlCommand { Action = "self-destruct" }));

    [Fact]
    public void StateEncodesWithoutMissingFields()
    {
        var json = FeatureWire.Encode(ControlState.Make(null, null, new[] { "lock" }));
        Assert.DoesNotContain("volume", json);
        Assert.Contains("\"kind\":\"state\"", json);
    }
}
