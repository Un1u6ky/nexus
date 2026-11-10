using Xunit;

namespace Nexus.RemoteDesktop.Tests;

public class BrowserTests
{
    const string Mac = "Mac._nexusrd._udp.local";

    static DesktopPeer Peer(string name) => new() { Id = Guid.NewGuid(), Name = name, Host = "10.0.0.8", Port = 5000 };

    [Fact]
    public void QuietComputerIsDroppedByTimeWithoutANewBrowse()
    {
        // The browser is never started, so nothing here reaches the system's DNS service.
        using var browser = new DesktopBrowser();
        var lists = new List<int>();
        browser.PeersChanged += found => lists.Add(found.Count);
        Assert.True(browser.Table.Upsert(Mac, Peer("Mac"), 1_000, 1_000));

        // Still fresh: it stays and nobody asks about it.
        Assert.Empty(browser.Sweep(5_000));
        Assert.Single(browser.Table.Snapshot());

        // Quiet for a while: it stays, and its name comes back to be asked about once.
        Assert.Equal(new[] { Mac }, browser.Sweep(10_000));
        Assert.Single(browser.Table.Snapshot());
        Assert.Empty(lists);

        // Quiet for too long: it leaves the list and the window is told.
        browser.Sweep(22_000);
        Assert.Empty(browser.Table.Snapshot());
        Assert.Equal(new[] { 0 }, lists);
    }

    [Fact]
    public void TouchedComputerStays()
    {
        using var browser = new DesktopBrowser();
        browser.Table.Upsert(Mac, Peer("Mac"), 1_000, 1_000);
        for (var now = 5_000L; now <= 120_000; now += 4_000)
        {
            browser.Table.Touch(Mac, now - 1_000);
            Assert.Empty(browser.Sweep(now));
        }

        Assert.Equal("Mac", Assert.Single(browser.Table.Snapshot()).Name);
    }

    [Fact]
    public void DroppedComputerComesBackWhenItAnswersAgain()
    {
        using var browser = new DesktopBrowser();
        browser.Want(Mac, 1_000);
        browser.Table.Upsert(Mac, Peer("Mac"), 1_000, 1_000);
        browser.Sweep(4_000);
        browser.Sweep(30_000);
        Assert.Empty(browser.Table.Snapshot());

        // The name the browse reported is asked about again later, not on every tick.
        Assert.Empty(browser.Sweep(33_000));
        Assert.Contains(Mac, browser.Sweep(62_000));

        // A dropped computer is not held back: an answer that arrives puts it on the list again.
        Assert.True(browser.Table.Upsert(Mac, Peer("Mac"), 62_000, 62_500));
        Assert.Single(browser.Table.Snapshot());

        // A name that never answers is given up.
        browser.Table.Remove(Mac, 63_000);
        for (var now = 70_000L; now <= 800_000; now += 4_000)
        {
            browser.Sweep(now);
        }

        Assert.Empty(browser.Sweep(900_000));
    }

    [Fact]
    public void FrameWithStartCodesIsNotSplitOnceTheSetsAreKnown()
    {
        var frame = new byte[] { 0, 0, 0, 1, 0x40, 1, 9, 0, 0, 0, 1, 0x26, 1, 7, 7 };
        Assert.True(HevcAnnex.AccessUnit(frame, true, out var first, out var sets));
        Assert.Same(frame, first);
        Assert.Single(sets);

        Assert.True(HevcAnnex.AccessUnit(frame, true, false, out var annex, out var none));
        Assert.Same(frame, annex);
        Assert.Empty(none);

        Assert.True(HevcAnnex.AccessUnit(frame, false, true, out annex, out none));
        Assert.Same(frame, annex);
        Assert.Empty(none);
    }
}
