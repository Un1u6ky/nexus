namespace Nexus.SharedPointer;

public enum PointerKind : byte
{
    Hello = 1,
    Enter = 2,
    Move = 3,
    Button = 4,
    Scroll = 5,
    Leave = 6,
    Key = 7,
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
        var id = new byte[16];
        NetworkGuid.Write(Id, id);
        PointerNative.Encode((int)Kind, id, X, Y, Width, Height, Button, Down ? 1 : 0, Scroll, bytes);
        return bytes;
    }

    public static bool TryDecode(ReadOnlySpan<byte> data, out PointerPacket packet)
    {
        packet = default;
        if (data.Length < Size)
        {
            return false;
        }

        var bytes = data[..Size].ToArray();
        var id = new byte[16];
        if (PointerNative.Decode(bytes, (nuint)bytes.Length, out var kind, id, out var x, out var y, out var width, out var height, out var button, out var down, out var scroll) != 0)
        {
            return false;
        }

        packet = new PointerPacket((PointerKind)kind, NetworkGuid.Read(id), x, y, width, height, button, down == 1, scroll);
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
