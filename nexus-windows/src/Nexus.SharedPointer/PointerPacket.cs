using System.Buffers.Binary;

namespace Nexus.SharedPointer;

public enum PointerKind : byte
{
    Hello = 1,
    Enter = 2,
    Move = 3,
    Button = 4,
    Scroll = 5,
    Leave = 6,
}

public readonly record struct PointerPacket(
    PointerKind Kind,
    Guid Id,
    int X,
    int Y,
    int Width,
    int Height,
    byte Button,
    bool Down,
    int Scroll)
{
    public const int Size = 40;
    public const int Port = 47621;

    public byte[] Encode()
    {
        var bytes = new byte[Size];
        bytes[0] = (byte)'N';
        bytes[1] = (byte)'X';
        bytes[2] = (byte)'S';
        bytes[3] = (byte)'P';
        bytes[4] = 1;
        bytes[5] = (byte)Kind;
        bytes[6] = Button;
        bytes[7] = Down ? (byte)1 : (byte)0;
        NetworkGuid.Write(Id, bytes.AsSpan(8, 16));
        BinaryPrimitives.WriteUInt16BigEndian(bytes.AsSpan(24, 2), (ushort)Math.Clamp(X, 0, ushort.MaxValue));
        BinaryPrimitives.WriteUInt16BigEndian(bytes.AsSpan(26, 2), (ushort)Math.Clamp(Y, 0, ushort.MaxValue));
        BinaryPrimitives.WriteUInt16BigEndian(bytes.AsSpan(28, 2), (ushort)Math.Clamp(Width, 0, ushort.MaxValue));
        BinaryPrimitives.WriteUInt16BigEndian(bytes.AsSpan(30, 2), (ushort)Math.Clamp(Height, 0, ushort.MaxValue));
        BinaryPrimitives.WriteInt16BigEndian(bytes.AsSpan(32, 2), (short)Math.Clamp(Scroll, short.MinValue, short.MaxValue));
        return bytes;
    }

    public static bool TryDecode(ReadOnlySpan<byte> data, out PointerPacket packet)
    {
        packet = default;
        if (data.Length < Size || data[0] != 'N' || data[1] != 'X' || data[2] != 'S' || data[3] != 'P' || data[4] != 1)
        {
            return false;
        }

        if (data[5] is < 1 or > 6)
        {
            return false;
        }

        packet = new PointerPacket(
            (PointerKind)data[5],
            NetworkGuid.Read(data.Slice(8, 16)),
            BinaryPrimitives.ReadUInt16BigEndian(data.Slice(24, 2)),
            BinaryPrimitives.ReadUInt16BigEndian(data.Slice(26, 2)),
            BinaryPrimitives.ReadUInt16BigEndian(data.Slice(28, 2)),
            BinaryPrimitives.ReadUInt16BigEndian(data.Slice(30, 2)),
            data[6],
            data[7] == 1,
            BinaryPrimitives.ReadInt16BigEndian(data.Slice(32, 2)));
        return true;
    }
}

static class NetworkGuid
{
    public static void Write(Guid id, Span<byte> destination)
    {
        Span<byte> mixed = stackalloc byte[16];
        id.TryWriteBytes(mixed);
        destination[0] = mixed[3];
        destination[1] = mixed[2];
        destination[2] = mixed[1];
        destination[3] = mixed[0];
        destination[4] = mixed[5];
        destination[5] = mixed[4];
        destination[6] = mixed[7];
        destination[7] = mixed[6];
        mixed.Slice(8, 8).CopyTo(destination.Slice(8, 8));
    }

    public static Guid Read(ReadOnlySpan<byte> source)
    {
        Span<byte> mixed = stackalloc byte[16];
        mixed[0] = source[3];
        mixed[1] = source[2];
        mixed[2] = source[1];
        mixed[3] = source[0];
        mixed[4] = source[5];
        mixed[5] = source[4];
        mixed[6] = source[7];
        mixed[7] = source[6];
        source.Slice(8, 8).CopyTo(mixed.Slice(8, 8));
        return new Guid(mixed);
    }
}

static class PointerClock
{
    public static long Now() => Environment.TickCount64;
}
