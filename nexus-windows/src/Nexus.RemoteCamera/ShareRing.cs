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

/// The frame Nexus Camera hands to other apps, and where a phone picture sits inside it. The frame is
/// 1080×1920 for a phone held upright and 1920×1080 for a phone on its side, so the picture fills it.
public static class CameraFit
{
    public const int Short = 1080;
    public const int Long = 1920;

    /// The frame for a picture of this shape: on its side when the picture is wider than tall.
    public static (int Width, int Height) Frame(int pictureWidth, int pictureHeight) =>
        pictureWidth > pictureHeight ? (Long, Short) : (Short, Long);

    /// The centered, even-aligned rectangle that keeps the picture's shape inside its frame. The rest stays black.
    public static (int Left, int Top, int Right, int Bottom) Into(int pictureWidth, int pictureHeight)
    {
        var (frameWidth, frameHeight) = Frame(pictureWidth, pictureHeight);
        if (pictureWidth <= 0 || pictureHeight <= 0)
        {
            return (0, 0, frameWidth, frameHeight);
        }

        var scale = Math.Min(frameWidth / (double)pictureWidth, frameHeight / (double)pictureHeight);
        var width = Math.Clamp((int)(pictureWidth * scale) & ~1, 2, frameWidth);
        var height = Math.Clamp((int)(pictureHeight * scale) & ~1, 2, frameHeight);
        var left = ((frameWidth - width) / 2) & ~1;
        var top = ((frameHeight - height) / 2) & ~1;
        return (left, top, left + width, top + height);
    }
}
