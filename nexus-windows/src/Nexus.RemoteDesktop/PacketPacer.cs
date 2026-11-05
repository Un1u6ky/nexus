using System.Diagnostics;

namespace Nexus.RemoteDesktop;

/// Spreads the packets of a large frame over a few milliseconds, the way Sunshine paces Moonlight's video.
/// A keyframe of several hundred datagrams sent in one burst overflows the Wi-Fi or socket queue and is lost,
/// and the viewer then waits a second for the next one. At most BatchPackets go out per window. The window
/// carries over from one frame to the next, so two frames back to back still do not form one burst.
public sealed class PacketPacer
{
    public const int BatchPackets = 64;
    public const long BitsPerSecond = 500_000_000;

    readonly long batchTicks;
    long windowEnd;
    int sent;

    public PacketPacer(long ticksPerSecond)
    {
        batchTicks = Math.Max(1, BatchPackets * (long)DesktopPacket.MaxDatagram * 8 * ticksPerSecond / BitsPerSecond);
    }

    public long BatchTicks => batchTicks;

    /// How long to wait before the next packet goes out, in ticks of the clock passed as now.
    public long Next(long now)
    {
        if (now >= windowEnd)
        {
            windowEnd = now + batchTicks;
            sent = 0;
        }

        long wait = 0;
        if (sent >= BatchPackets)
        {
            wait = windowEnd - now;
            windowEnd += batchTicks;
            sent = 0;
        }

        sent++;
        return wait;
    }

    /// Waits on the send thread. The gaps are about a millisecond, shorter than a timer sleep.
    public static void Wait(long ticks)
    {
        if (ticks <= 0)
        {
            return;
        }

        var until = Stopwatch.GetTimestamp() + ticks;
        var spinner = new SpinWait();
        while (Stopwatch.GetTimestamp() < until)
        {
            spinner.SpinOnce(-1);
        }
    }
}
