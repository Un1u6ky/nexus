using Nexus.FindDevice;
using Xunit;

namespace Nexus.FindDevice.Tests;

public class FindWritesTests
{
    static byte[] Bytes(int count, byte value) => Enumerable.Repeat(value, count).ToArray();

    [Fact]
    public void PiecesWithOffsetsMakeOnePacket()
    {
        var writes = new FindWrites();
        Assert.Null(writes.Write("mac", 0, Bytes(100, 7)));
        var packet = writes.Write("mac", 100, Bytes(60, 8));
        Assert.NotNull(packet);
        Assert.Equal(FindWrites.Packet, packet!.Length);
        Assert.Equal(7, packet[99]);
        Assert.Equal(8, packet[100]);
        Assert.Equal(0, writes.Count);
    }

    [Fact]
    public void AnOffsetPastTheWrittenBytesOrThePacketIsDropped()
    {
        var writes = new FindWrites();
        // Before, an offset of 65 000 grew the buffer to 64 KB for that sender.
        Assert.Null(writes.Write("odd", 65_000, Bytes(10, 1)));
        Assert.Equal(0, writes.Count);

        Assert.Null(writes.Write("gap", 0, Bytes(20, 1)));
        Assert.Null(writes.Write("gap", 40, Bytes(20, 1)));
        Assert.Equal(0, writes.Count);

        Assert.Null(writes.Write("end", 0, Bytes(155 - 1, 1)));
        Assert.NotNull(writes.Write("end", 154, Bytes(500, 2)));
        Assert.Null(writes.Write("past", 155, Bytes(1, 1)));
        Assert.Equal(0, writes.Count);
    }

    [Fact]
    public void ManySendersAndOldPiecesAreNotKept()
    {
        long now = 0;
        var writes = new FindWrites(() => now);
        for (var sender = 0; sender < 50; sender++)
        {
            now += 10;
            writes.Write($"device {sender}", 0, Bytes(10, 1));
        }

        Assert.Equal(FindWrites.MaxSenders, writes.Count);

        now += (long)FindWrites.Keep.TotalMilliseconds;
        writes.Write("late", 0, Bytes(10, 1));
        Assert.Equal(1, writes.Count);

        writes.Forget("late");
        Assert.Equal(0, writes.Count);
    }
}
