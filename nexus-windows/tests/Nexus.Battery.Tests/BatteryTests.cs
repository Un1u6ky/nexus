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
