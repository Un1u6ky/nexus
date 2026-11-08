namespace Nexus.RemoteCamera;

/// Three staging slots between the decode thread, which fills one, and the Nexus Camera thread, which reads one.
/// The decode thread never waits for the reader: it fills a slot that nobody reads and that holds no unread picture,
/// and a newer picture replaces one the reader has not taken yet. With three slots one is always free.
public sealed class ShareRing
{
    public const int Slots = 3;

    readonly object gate = new();
    int pending = -1;
    int reading = -1;

    /// A slot the decode thread may write now.
    public int Free()
    {
        lock (gate)
        {
            for (var slot = 0; slot < Slots; slot++)
            {
                if (slot != pending && slot != reading)
                {
                    return slot;
                }
            }

            return -1;
        }
    }

    /// The slot now holds the newest picture. An older picture nobody took is dropped.
    public void Publish(int slot)
    {
        lock (gate)
        {
            pending = slot;
        }
    }

    /// The newest picture for the reader, or -1. The slot stays the reader's until Done.
    public int Take()
    {
        lock (gate)
        {
            var slot = pending;
            if (slot >= 0)
            {
                pending = -1;
                reading = slot;
            }

            return slot;
        }
    }

    public void Done()
    {
        lock (gate)
        {
            reading = -1;
        }
    }

    public void Clear()
    {
        lock (gate)
        {
            pending = -1;
            reading = -1;
        }
    }
}

/// Where a phone picture sits inside the portrait 1080×1920 picture that Nexus Camera offers to other apps.
public static class CameraFit
{
    public const int Width = 1080;
    public const int Height = 1920;

    /// The centered, even-aligned rectangle that keeps the picture's shape. The rest of the frame stays black.
    public static (int Left, int Top, int Right, int Bottom) Into(int pictureWidth, int pictureHeight)
    {
        if (pictureWidth <= 0 || pictureHeight <= 0)
        {
            return (0, 0, Width, Height);
        }

        var scale = Math.Min(Width / (double)pictureWidth, Height / (double)pictureHeight);
        var width = Math.Clamp((int)(pictureWidth * scale) & ~1, 2, Width);
        var height = Math.Clamp((int)(pictureHeight * scale) & ~1, 2, Height);
        var left = ((Width - width) / 2) & ~1;
        var top = ((Height - height) / 2) & ~1;
        return (left, top, left + width, top + height);
    }
}
