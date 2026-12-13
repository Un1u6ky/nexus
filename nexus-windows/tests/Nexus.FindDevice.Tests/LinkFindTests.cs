using Nexus.FindDevice;
using Xunit;

namespace Nexus.FindDevice.Tests;

public class LinkFindTests
{
    static byte[] Ring() => Enumerable.Range(0, FindWrites.Packet).Select(i => (byte)i).ToArray();

    static byte[] Piece(byte index, byte count, byte[] bytes) => new byte[] { LinkFind.Mark, index, count }.Concat(bytes).ToArray();

    [Fact]
    public void OnePieceIsThePacket()
    {
        Assert.Equal(Ring(), new LinkFind().Add(Piece(0, 1, Ring())));
    }

    [Fact]
    public void TwoPiecesMakeOnePacket()
    {
        var link = new LinkFind();
        Assert.Null(link.Add(Piece(0, 2, Ring()[..100])));
        Assert.Equal(Ring(), link.Add(Piece(1, 2, Ring()[100..])));
        Assert.Null(link.Add(Piece(1, 2, Ring()[100..])));
    }

    [Fact]
    public void MacWithMinimumMtuDeliversSignedPacket()
    {
        var link = new LinkFind();
        var parts = Ring().Chunk(17).ToArray();
        Assert.Equal(10, parts.Length);
        for (byte i = 0; i < 9; i++) Assert.Null(link.Add(Piece(i, 10, parts[i])));
        Assert.Equal(Ring(), link.Add(Piece(9, 10, parts[9])));
    }

    [Fact]
    public void StopReplacesUnfinishedRing()
    {
        var link = new LinkFind();
        var stop = Ring().Reverse().ToArray();
        Assert.Null(link.Add(Piece(0, 2, Ring()[..100])));
        Assert.Equal(stop, link.Add(Piece(0, 1, stop)));
        Assert.Null(link.Add(Piece(1, 2, Ring()[100..])));
    }

    [Fact]
    public void InvalidSequenceCannotFinishWithBytesFromAnotherPacket()
    {
        var link = new LinkFind();
        Assert.Null(link.Add(Piece(0, 1, Ring()[..100])));
        Assert.Null(link.Add(Piece(0, 3, Ring()[..50])));
        Assert.Null(link.Add(Piece(2, 3, Ring()[100..])));
        Assert.Null(link.Add(Piece(1, 3, Ring()[50..100])));
        Assert.Null(link.Add(Piece(0, 2, Ring()[..100])));
        Assert.Null(link.Add(Piece(1, 2, Ring()[99..])));
        Assert.Equal(Ring(), link.Add(Piece(0, 1, Ring())));
    }

    [Fact]
    public void BadPiecesAreDropped()
    {
        var link = new LinkFind();
        Assert.Null(link.Add(new byte[] { LinkFind.Mark, 2, 2, 1 }));
        Assert.Null(link.Add(new byte[] { 0x00, 0, 1, 1 }));
        Assert.Null(link.Add(new byte[] { LinkFind.Mark, 0, 0, 1 }));
        Assert.Null(link.Add(new byte[] { LinkFind.Mark, 0, 1 }));
        Assert.Null(link.Add(Piece(0, 1, new byte[LinkFind.Longest + 1])));
    }
}
