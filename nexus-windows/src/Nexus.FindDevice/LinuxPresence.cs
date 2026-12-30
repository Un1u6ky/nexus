namespace Nexus.FindDevice;

// Linux returns its short v2 presence on Link after reading this PC's Info.
// Only a rotating id resolved by the core can refresh a trusted device here.
public static class LinuxPresence
{
    public static Guid? Resolve(ReadOnlySpan<byte> data, Func<Guid, Guid> resolve)
    {
        if (data.Length != 21 || data[0] != 2 || data[1] != 3 || data[20] != 0) return null;
        var seen = new Guid(data.Slice(2, 16), bigEndian: true);
        var peer = resolve(seen);
        return peer == seen || peer == Guid.Empty ? null : peer;
    }
}
