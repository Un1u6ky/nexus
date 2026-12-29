using Nexus.FindDevice;
using Xunit;

namespace Nexus.FindDevice.Tests;

public class ScanScheduleTests
{
    [Fact]
    public void InterruptedBurstResumesAsSoonAsRadioIsFree()
    {
        var scans = new ScanSchedule();
        Assert.True(scans.Due(0, false));
        scans.Finish(0, true);
        Assert.False(scans.Due(19_999, false));
        Assert.True(scans.Due(20_000, false));
        scans.Finish(20_000, false);
        Assert.True(scans.Due(24_000, false));
    }

    [Fact]
    public void LinuxShortensTheCycleOnlyWhileRecentlyHeard()
    {
        var scans = new ScanSchedule();
        scans.HeardLinux(1_000);
        scans.Finish(0, true);
        Assert.False(scans.Due(7_999, false));
        Assert.True(scans.Due(8_000, false));
        scans.Finish(82_000, true);
        Assert.True(scans.Due(90_000, false));
        Assert.False(scans.Due(91_000, false));
        Assert.True(scans.Due(91_000, true));
        Assert.True(scans.Due(102_000, false));
    }
}
