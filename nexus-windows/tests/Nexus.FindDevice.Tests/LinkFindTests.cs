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
