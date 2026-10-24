namespace Nexus.SharedPointer;

public static class PointerModifiers
{
    public static byte Apply(byte held, ushort virtualKey, bool down)
    {
        var bit = virtualKey switch
        {
            0x10 or 0xA0 or 0xA1 => (byte)1,
            0x11 or 0xA2 or 0xA3 => (byte)2,
            0x12 or 0xA4 or 0xA5 => (byte)4,
            0x5B or 0x5C => (byte)8,
            _ => (byte)0,
        };
        if (bit == 0)
        {
            return held;
        }

        return down ? (byte)(held | bit) : (byte)(held & ~bit);
    }
}

public static class PointerWheel
{
    public static short ForMac(short delta) => delta == short.MinValue ? delta : (short)-delta;
}

public static class PointerDrag
{
    public static bool Offer(bool entered, bool buttonDown, IReadOnlyList<string> paths, Guid? neighbor, out Guid id)
    {
        id = default;
        if (!entered || !buttonDown || neighbor is not Guid chosen || paths.Count == 0)
        {
            return false;
        }

        id = chosen;
        return true;
    }
}
