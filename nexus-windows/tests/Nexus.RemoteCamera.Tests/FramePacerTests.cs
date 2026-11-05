using Nexus.RemoteCamera;
using Xunit;

namespace Nexus.RemoteCamera.Tests;

public class FramePacerTests
{
    const double Frame = 1000.0 / 30;

    [Fact]
    public void FramesThatArriveTogetherAreShownOneFrameApart()
    {
        var pacer = new FramePacer();
        var first = pacer.Due(1000, 0);
        Assert.Equal(1000 + FramePacer.StartDelayMs, first, 3);

        // Two frames captured a frame apart reach the PC at the same moment after a pause.
        var second = pacer.Due(1060, Frame);
        var third = pacer.Due(1060, 2 * Frame);
        Assert.InRange(third - second, Frame - 1, Frame + 1);
    }

    [Fact]
    public void ALateFrameIsShownAtOnceAndTheDelayGrows()
    {
        var pacer = new FramePacer();
        pacer.Due(1000, 0);
        Assert.Equal(1200, pacer.Due(1200, Frame), 3);

        // The next frame keeps the longer delay, so it waits its full frame time.
        Assert.Equal(1200 + Frame, pacer.Due(1200, 2 * Frame), 3);
    }

    [Fact]
    public void TheDelayStaysBelowItsCeiling()
    {
        var pacer = new FramePacer();
        pacer.Due(1000, 0);
        pacer.Due(1500, Frame);
        Assert.True(pacer.Due(1500, 2 * Frame) - 1500 <= FramePacer.MaxDelayMs);
    }

    [Fact]
    public void ACameraRestartStartsANewSchedule()
    {
        var pacer = new FramePacer();
        pacer.Due(1000, 50_000);
        Assert.Equal(2000 + FramePacer.StartDelayMs, pacer.Due(2000, 10), 3);
    }
}
