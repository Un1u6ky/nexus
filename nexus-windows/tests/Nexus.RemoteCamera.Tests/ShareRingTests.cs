using Nexus.RemoteCamera;
using Xunit;

namespace Nexus.RemoteCamera.Tests;

public class ShareRingTests
{
    [Fact]
    public void TheDecodeThreadNeverWritesTheSlotBeingRead()
    {
        var ring = new ShareRing();
        var first = ring.Free();
        ring.Publish(first);
        Assert.Equal(first, ring.Take());

        // While the reader holds the first slot, every new picture goes elsewhere.
        for (var picture = 0; picture < 10; picture++)
        {
            var slot = ring.Free();
            Assert.NotEqual(first, slot);
            Assert.InRange(slot, 0, ShareRing.Slots - 1);
            ring.Publish(slot);
        }
    }

    [Fact]
    public void ThereIsAlwaysAFreeSlot()
    {
        var ring = new ShareRing();
        ring.Publish(ring.Free());
        ring.Take();
        ring.Publish(ring.Free());
        var free = ring.Free();
        Assert.True(free >= 0);
    }

    [Fact]
    public void TheReaderGetsOnlyTheNewestPicture()
    {
        var ring = new ShareRing();
        var older = ring.Free();
        ring.Publish(older);
        var newer = ring.Free();
        Assert.NotEqual(older, newer);
        ring.Publish(newer);
        Assert.Equal(newer, ring.Take());
        ring.Done();
        Assert.Equal(-1, ring.Take());
    }

    [Fact]
    public void ClearDropsTheUnreadPicture()
    {
        var ring = new ShareRing();
        ring.Publish(ring.Free());
        ring.Clear();
        Assert.Equal(-1, ring.Take());
    }
}

public class CameraFitTests
{
    [Fact]
    public void APortraitPictureFillsTheFrame()
    {
        Assert.Equal((0, 0, CameraFit.Width, CameraFit.Height), CameraFit.Into(1080, 1920));
    }

    [Fact]
    public void ALandscapePictureIsCenteredWithEvenEdges()
    {
        var (left, top, right, bottom) = CameraFit.Into(1920, 1080);
        Assert.Equal(0, left);
        Assert.Equal(CameraFit.Width, right);
        Assert.Equal(0, top % 2);
        Assert.Equal(0, (bottom - top) % 2);
        Assert.InRange(bottom - top, 604, 608);
        Assert.InRange(top + (bottom - top) / 2, CameraFit.Height / 2 - 2, CameraFit.Height / 2 + 2);
    }
}
