namespace Nexus.FindDevice;

/// Long Bluetooth writes of a Find packet arrive in pieces with an offset; the packet is whole at 155 bytes.
/// One buffer per sender. A sender may not grow its buffer past the packet, at most <see cref="MaxSenders"/>
/// senders are held at once, and a buffer that is not finished within <see cref="Keep"/> is dropped, so a
/// device that writes odd offsets or many new addresses cannot make this PC hold memory for it.
public sealed class FindWrites
{
    public const int Packet = 155;
    public const int MaxSenders = 8;
    public static readonly TimeSpan Keep = TimeSpan.FromSeconds(30);

    readonly Dictionary<string, (byte[] Buffer, int Length, long Started)> writes = new();
    readonly Func<long> clock;

    public FindWrites(Func<long>? clock = null)
    {
        this.clock = clock ?? (() => Environment.TickCount64);
    }

    /// How many senders have a packet in progress.
    public int Count
    {
        get
        {
            lock (writes)
            {
                return writes.Count;
            }
        }
    }

    /// Adds one piece. Returns the whole packet once 155 bytes are in, otherwise null. A piece that starts past
    /// what is already written, or at or past the end of the packet, drops what this sender wrote.
    public byte[]? Write(string sender, long offset, ReadOnlySpan<byte> piece)
    {
        lock (writes)
        {
            var now = clock();
            Expire(now);

            writes.TryGetValue(sender, out var entry);
            if (offset == 0 || entry.Buffer is null)
            {
                if (offset != 0)
                {
                    return null;
                }

                if (!writes.ContainsKey(sender) && writes.Count >= MaxSenders)
                {
                    DropOldest();
                }

                entry = (new byte[Packet], 0, now);
            }

            if (offset > entry.Length || offset >= Packet)
            {
                writes.Remove(sender);
                return null;
            }

            // Bytes past the packet are not kept, as before: the packet is the first 155 bytes.
            var take = Math.Min(piece.Length, Packet - (int)offset);
            piece[..take].CopyTo(entry.Buffer.AsSpan((int)offset));
            entry.Length = (int)offset + take;
            if (entry.Length < Packet)
            {
                writes[sender] = entry;
                return null;
            }

            writes.Remove(sender);
            return entry.Buffer;
        }
    }

    /// The sender disconnected: forget what it wrote.
    public void Forget(string sender)
    {
        lock (writes)
        {
            writes.Remove(sender);
        }
    }

    void Expire(long now)
    {
        var keep = (long)Keep.TotalMilliseconds;
        foreach (var stale in writes.Where(item => now - item.Value.Started >= keep).Select(item => item.Key).ToList())
        {
            writes.Remove(stale);
        }
    }

    void DropOldest()
    {
        var oldest = writes.MinBy(item => item.Value.Started).Key;
        writes.Remove(oldest);
    }
}
