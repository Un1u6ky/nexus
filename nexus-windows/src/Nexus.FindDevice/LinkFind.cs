namespace Nexus.FindDevice;

/// One signed Find packet from a Mac or iPhone subscription. The first three
/// bytes are "F", the zero-based fragment index and the number of fragments.
public sealed class LinkFind
{
    public const byte Mark = 0x46;
    public const int Longest = FindWrites.Packet;

    readonly byte[] buffer = new byte[Longest];
    int length;
    int next;
    int count;

    public byte[]? Add(byte[] piece)
    {
        if (piece.Length < 4 || piece[0] != Mark || piece[2] == 0 || piece[2] > Longest || piece[1] >= piece[2])
        {
            return null;
        }

        // A stop can replace a ring while the sender is waiting for buffer space.
        if (piece[1] == 0)
        {
            count = piece[2];
            length = next = 0;
        }

        if (piece[2] != count || piece[1] != next || piece.Length - 3 > Longest - length)
        {
            count = 0;
            return null;
        }

        piece.AsSpan(3).CopyTo(buffer.AsSpan(length));
        length += piece.Length - 3;
        if (++next < count) return null;
        count = 0;
        return length == Longest ? buffer.ToArray() : null;
    }
}
