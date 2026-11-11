using Nexus.Battery;
using Xunit;

namespace Nexus.Battery.Tests;

public class BatteryTests
{
    [Fact]
    public void TheLineMatchesTheOtherComputers()
    {
        Assert.Equal("80%, charging", WindowsBattery.Line(80, "charging"));
        Assert.Equal("Charging", WindowsBattery.Line(null, "charging"));
        Assert.Equal("100%, full", WindowsBattery.Line(100, "full"));
        Assert.Equal("Full", WindowsBattery.Line(null, "full"));
        Assert.Equal("70%", WindowsBattery.Line(70, "unplugged"));
        Assert.Equal("On battery", WindowsBattery.Line(null, "unplugged"));
        Assert.Equal("No battery", WindowsBattery.Line(10, "none"));
    }

    [Fact]
    public void TheCardPictureFollowsTheLevelAndTheCharger()
    {
        Assert.Equal("\uE850", WindowsBattery.Glyph(0, "unplugged"));
        Assert.Equal("\uE855", WindowsBattery.Glyph(52, "unplugged"));
        Assert.Equal("\uE83F", WindowsBattery.Glyph(100, "full"));
        Assert.Equal("\uE83F", WindowsBattery.Glyph(null, "full"));
        Assert.Equal("\uE85A", WindowsBattery.Glyph(3, "charging"));
        Assert.Equal("\uE862", WindowsBattery.Glyph(80, "charging"));
        Assert.Equal("\uEA93", WindowsBattery.Glyph(100, "charging"));
        Assert.Equal("", WindowsBattery.Glyph(40, "none"));
    }

    [Fact]
    public void LowMeansTwentyPercentOrLessWithoutACharger()
    {
        Assert.True(WindowsBattery.Low(20, "unplugged"));
        Assert.False(WindowsBattery.Low(21, "unplugged"));
        Assert.False(WindowsBattery.Low(5, "charging"));
        Assert.False(WindowsBattery.Low(null, "unplugged"));
        Assert.Equal("On battery", WindowsBattery.StateName("unplugged"));
        Assert.Equal("No battery", WindowsBattery.StateName("none"));
    }

    [Fact]
    public void ThisPcReportsAKnownBatteryState()
    {
        var (percent, state) = WindowsBattery.Read();
        Assert.Contains(state, new[] { "charging", "full", "unplugged", "none" });
        if (percent is int level)
        {
            Assert.InRange(level, 0, 100);
        }
    }
}
