using Nexus.RemoteDesktop;
using Xunit;

namespace Nexus.RemoteDesktop.Tests;

public class CursorTests
{
    // The Nexus display sits to the right of a 2560-pixel main monitor.
    static readonly DesktopRect Display = new(2560, 0, 3024, 1964);

    [Fact]
    public void PointerOnAMonitorRightOfTheMainOneReachesItsRightEdge()
    {
        using var cursor = new DesktopCursor();
        cursor.Place(2560 + 3000, 1000, Display);
        var update = cursor.Take(3024, 1964, Display);
        Assert.NotNull(update);
        Assert.Equal(3000, update.Value.X);
        Assert.Equal(1000, update.Value.Y);
    }

    [Fact]
    public void PointerScalesToASmallerFrame()
    {
        using var cursor = new DesktopCursor();
        cursor.Place(2560 + 1512, 982, Display);
        var update = cursor.Take(1512, 982, Display);
        Assert.NotNull(update);
        Assert.Equal(756, update.Value.X);
        Assert.Equal(491, update.Value.Y);
    }

    [Fact]
    public void PointerOnTheMainMonitorIsUnchanged()
    {
        using var cursor = new DesktopCursor();
        cursor.Place(100, 200, new DesktopRect(0, 0, 2560, 1440));
        var update = cursor.Take(2560, 1440, new DesktopRect(0, 0, 2560, 1440));
        Assert.Equal(100, update!.Value.X);
        Assert.Equal(200, update.Value.Y);
    }
}
