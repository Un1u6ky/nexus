namespace Nexus.FindDevice;

/// A Find packet that an iPhone linked to this PC sends as notifications on its link characteristic, in pieces:
/// "F", the piece, the count, then the bytes. Piece 0 starts over.
public sealed class LinkFind
{
    public const byte Mark = 0x46;
    public const int Longest = 512;

    byte[]?[]? pieces;

    public byte[]? Add(byte[] piece)
    {
        if (piece.Length < 4 || piece[0] != Mark || piece[2] == 0 || piece[1] >= piece[2])
        {
            return null;
        }

        if (piece[1] == 0 || pieces is null || pieces.Length != piece[2])
        {
            pieces = new byte[]?[piece[2]];
        }

        pieces[piece[1]] = piece[3..];
        if (pieces.Any(part => part is null))
        {
            return null;
        }

        var packet = pieces.SelectMany(part => part!).ToArray();
        pieces = null;
        return packet.Length <= Longest ? packet : null;
    }
}
