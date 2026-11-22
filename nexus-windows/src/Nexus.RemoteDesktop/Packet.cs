using System.Buffers.Binary;

namespace Nexus.RemoteDesktop;

public enum DesktopPacketKind : byte
{
    Video = 1,
    RequestKeyframe = 2,
    MouseMove = 3,
    MouseButton = 4,
    Key = 5,
    Hello = 6,
    Accept = 7,
    Reject = 8,
    Scroll = 9,
    Parity = 10,
    Parity2 = 11,
    Trace = 12,
    Cursor = 13,
    /// A viewer asks a trusted computer at a known address whether it shares its screen. Mesh networks carry no mDNS.
    Probe = 14,
    /// The answer to a probe: the host's id and its mode.
    Present = 15,
    /// The host's answer to a hello: its nonce, open. Nothing changes on the host until the viewer proves the key.
    Challenge = 16,
    /// The viewer's answer to a challenge, sealed with the new session key. It proves the viewer holds the key.
    Answer = 17,
    /// Sealed, from the viewer every 2 seconds and answered by the host. A host that hears nothing for 10 seconds
    /// lets the viewer go.
    Keepalive = 18,
}

public sealed class DesktopPacket
{
    public const int HeaderSize = 28;
    /// Version 2: a hello carries a rotating id and a nonce, and each session has its own key. Version 1 is dropped.
    public const byte Version = 2;
    public const int NonceSize = 16;
    public const int SealOverhead = 28;
    public const int MaxDatagram = 1200;
    public const int MaxPayload = MaxDatagram - HeaderSize - SealOverhead;
    public const int ShardSize = MaxPayload - 2;
    public const int FecGroup = 8;
    public const ushort KeyframeFlag = 1;
    // Flag 2 once marked a JPEG still picture. Nothing sends or reads it now; keep the bit free.
    public const ushort NaturalScrollFlag = 4;
    /// On a hello: the viewer asks the host for a new virtual monitor. Width and Height carry the viewer's screen in pixels.
    public const ushort VirtualDisplayFlag = 8;
    public const ushort CursorPositionFlag = 1;
    public const ushort CursorShapeFlag = 2;
    public const ushort CursorVisibleFlag = 4;
    public static ReadOnlySpan<byte> Magic => "NXRD"u8;

    public DesktopPacketKind Kind { get; init; }
    public ushort Flags { get; init; }
    public uint Session { get; init; }
    public uint FrameId { get; init; }
    public ushort FragmentIndex { get; init; }
    public ushort FragmentCount { get; init; } = 1;
    public uint Timestamp { get; init; }
    public ushort Width { get; init; }
    public ushort Height { get; init; }
    public byte[] Payload { get; init; } = Array.Empty<byte>();

    public bool IsKeyframe => (Flags & KeyframeFlag) != 0;

    public byte[] Encode()
    {
        var bytes = new byte[HeaderSize + Payload.Length];
        WriteHeader(bytes);
        Payload.CopyTo(bytes.AsSpan(HeaderSize));
        return bytes;
    }

    public void WriteHeader(Span<byte> bytes)
    {
        Magic.CopyTo(bytes);
        bytes[4] = Version;
        bytes[5] = (byte)Kind;
        BinaryPrimitives.WriteUInt16BigEndian(bytes[6..], Flags);
        BinaryPrimitives.WriteUInt32BigEndian(bytes[8..], Session);
        BinaryPrimitives.WriteUInt32BigEndian(bytes[12..], FrameId);
        BinaryPrimitives.WriteUInt16BigEndian(bytes[16..], FragmentIndex);
        BinaryPrimitives.WriteUInt16BigEndian(bytes[18..], FragmentCount);
        BinaryPrimitives.WriteUInt32BigEndian(bytes[20..], Timestamp);
        BinaryPrimitives.WriteUInt16BigEndian(bytes[24..], Width);
        BinaryPrimitives.WriteUInt16BigEndian(bytes[26..], Height);
    }

    public static DesktopPacket? Decode(ReadOnlySpan<byte> data)
    {
        if (data.Length < HeaderSize || !data[..4].SequenceEqual(Magic) || data[4] != Version)
        {
            return null;
        }

        if (!Enum.IsDefined(typeof(DesktopPacketKind), data[5]))
        {
            return null;
        }

        return new DesktopPacket
        {
            Kind = (DesktopPacketKind)data[5],
            Flags = BinaryPrimitives.ReadUInt16BigEndian(data[6..]),
            Session = BinaryPrimitives.ReadUInt32BigEndian(data[8..]),
            FrameId = BinaryPrimitives.ReadUInt32BigEndian(data[12..]),
            FragmentIndex = BinaryPrimitives.ReadUInt16BigEndian(data[16..]),
            FragmentCount = BinaryPrimitives.ReadUInt16BigEndian(data[18..]),
            Timestamp = BinaryPrimitives.ReadUInt32BigEndian(data[20..]),
            Width = BinaryPrimitives.ReadUInt16BigEndian(data[24..]),
            Height = BinaryPrimitives.ReadUInt16BigEndian(data[26..]),
            Payload = data[HeaderSize..].ToArray(),
        };
    }

    public static DesktopPacket[] VideoPackets(uint session, uint frameId, uint timestamp, ushort width, ushort height, bool keyframe, byte[] payload)
    {
        var chunks = Math.Max(1, (payload.Length + ShardSize - 1) / ShardSize);
        var safeCount = (ushort)Math.Min(chunks, ushort.MaxValue);
        var packets = new DesktopPacket[safeCount];
        var flags = (ushort)(keyframe ? KeyframeFlag : 0);
        var offset = 0;
        for (var index = 0; index < safeCount; index++)
        {
            var end = Math.Min(offset + ShardSize, payload.Length);
            var slice = offset < payload.Length ? payload[offset..end] : Array.Empty<byte>();
            packets[index] = new DesktopPacket
            {
                Kind = DesktopPacketKind.Video,
                Flags = flags,
                Session = session,
                FrameId = frameId,
                FragmentIndex = (ushort)index,
                FragmentCount = safeCount,
                Timestamp = timestamp,
                Width = width,
                Height = height,
                Payload = slice,
            };
            offset = end;
        }

        return packets;
    }

    internal static DesktopPacket[] CursorPackets(uint session, CursorUpdate update)
    {
        var packets = new List<DesktopPacket>();
        if (update.ShapeChanged && update.Pixels is { Length: > 0 })
        {
            var chunks = Math.Max(1, (update.Pixels.Length + MaxPayload - 1) / MaxPayload);
            var count = (ushort)Math.Min(chunks, ushort.MaxValue);
            var hot = ((uint)(ushort)update.HotX << 16) | (ushort)update.HotY;
            var offset = 0;
            for (var index = 0; index < count; index++)
            {
                var end = Math.Min(offset + MaxPayload, update.Pixels.Length);
                packets.Add(new DesktopPacket
                {
                    Kind = DesktopPacketKind.Cursor,
                    Flags = CursorShapeFlag,
                    Session = session,
                    FrameId = update.ShapeId,
                    FragmentIndex = (ushort)index,
                    FragmentCount = count,
                    Timestamp = hot,
                    Width = update.Width,
                    Height = update.Height,
                    Payload = update.Pixels[offset..end],
                });
                offset = end;
            }
        }

        if (update.PositionChanged)
        {
            var payload = new byte[8];
            BinaryPrimitives.WriteInt32BigEndian(payload, update.X);
            BinaryPrimitives.WriteInt32BigEndian(payload.AsSpan(4), update.Y);
            packets.Add(new DesktopPacket
            {
                Kind = DesktopPacketKind.Cursor,
                Flags = (ushort)(CursorPositionFlag | (update.Visible ? CursorVisibleFlag : 0)),
                Session = session,
                FragmentCount = 1,
                Payload = payload,
            });
        }

        return packets.ToArray();
    }

    public static DesktopPacket[] ProtectedVideoPackets(uint session, uint frameId, uint timestamp, ushort width, ushort height, bool keyframe, byte[] payload)
    {
        var video = VideoPackets(session, frameId, timestamp, width, height, keyframe, payload);
        var packets = new List<DesktopPacket>(video.Length + (video.Length + FecGroup - 1) / FecGroup);
        var groupStart = 0;
        while (groupStart < video.Length)
        {
            var groupEnd = Math.Min(groupStart + FecGroup, video.Length);
            var group = video[groupStart..groupEnd];
            packets.AddRange(group);
            packets.Add(ParityPacket(group));
            packets.Add(ParityPacket2(group));
            groupStart = groupEnd;
        }

        return packets.ToArray();
    }

    static DesktopPacket ParityPacket(DesktopPacket[] group)
    {
        var first = group[0];
        var xor = Array.Empty<byte>();
        var finalLength = ShardSize;
        foreach (var packet in group)
        {
            var bytes = packet.Payload;
            if (packet.FragmentIndex + 1 == packet.FragmentCount)
            {
                finalLength = bytes.Length;
            }

            if (xor.Length < bytes.Length)
            {
                var grown = new byte[bytes.Length];
                xor.CopyTo(grown, 0);
                xor = grown;
            }

            for (var offset = 0; offset < bytes.Length; offset++)
            {
                xor[offset] ^= bytes[offset];
            }
        }

        var spare = new byte[2 + xor.Length];
        spare[0] = (byte)(finalLength >> 8);
        spare[1] = (byte)finalLength;
        xor.CopyTo(spare, 2);
        return new DesktopPacket
        {
            Kind = DesktopPacketKind.Parity,
            Flags = first.Flags,
            Session = first.Session,
            FrameId = first.FrameId,
            FragmentIndex = first.FragmentIndex,
            FragmentCount = first.FragmentCount,
            Timestamp = first.Timestamp,
            Width = first.Width,
            Height = first.Height,
            Payload = spare,
        };
    }

    static DesktopPacket ParityPacket2(DesktopPacket[] group)
    {
        var first = group[0];
        var length = 0;
        var finalLength = ShardSize;
        foreach (var packet in group)
        {
            if (packet.Payload.Length > length)
            {
                length = packet.Payload.Length;
            }

            if (packet.FragmentIndex + 1 == packet.FragmentCount)
            {
                finalLength = packet.Payload.Length;
            }
        }

        var mixed = new byte[length];
        foreach (var packet in group)
        {
            var coef = Gf256.Exp[packet.FragmentIndex - first.FragmentIndex];
            Gf256.XorMul(ref mixed, packet.Payload, coef);
        }

        var spare = new byte[2 + mixed.Length];
        spare[0] = (byte)(finalLength >> 8);
        spare[1] = (byte)finalLength;
        mixed.CopyTo(spare, 2);
        return new DesktopPacket
        {
            Kind = DesktopPacketKind.Parity2,
            Flags = first.Flags,
            Session = first.Session,
            FrameId = first.FrameId,
            FragmentIndex = first.FragmentIndex,
            FragmentCount = first.FragmentCount,
            Timestamp = first.Timestamp,
            Width = first.Width,
            Height = first.Height,
            Payload = spare,
        };
    }
}

public sealed class AssembledFrame
{
    public required uint Id { get; init; }
    public required bool IsKeyframe { get; init; }
    public required ushort Width { get; init; }
    public required ushort Height { get; init; }
    public required uint Timestamp { get; init; }
    public required byte[] Payload { get; init; }
}

public struct FrameAssembler
{
    bool active;
    bool sawFrame;
    uint latestId;
    uint frameId;
    ushort count;
    bool[] got = Array.Empty<bool>();
    byte[][] parts = Array.Empty<byte[]>();
    int received;
    bool isKeyframe;
    ushort width;
    ushort height;
    uint timestamp;
    Dictionary<int, byte[]> parity = new();
    Dictionary<int, byte[]> parity2 = new();

    public FrameAssembler()
    {
    }

    public uint? CurrentFrameId => active ? frameId : null;
    public bool ReplacedUnfinishedFrame { get; private set; }
    public uint ReplacedId { get; private set; }
    public bool ReplacedKeyframe { get; private set; }
    public string ReplacedMissing { get; private set; } = "";

    public AssembledFrame? Ingest(DesktopPacket packet)
    {
        if (packet.Kind is not DesktopPacketKind.Video and not DesktopPacketKind.Parity and not DesktopPacketKind.Parity2 || packet.FragmentCount == 0 || packet.FragmentCount > 4096 || packet.FragmentIndex >= packet.FragmentCount)
        {
            return null;
        }

        ReplacedUnfinishedFrame = false;
        if (!sawFrame || Newer(packet.FrameId, latestId))
        {
            if (active)
            {
                ReplacedUnfinishedFrame = true;
                ReplacedId = frameId;
                ReplacedKeyframe = isKeyframe;
                ReplacedMissing = Missing();
            }

            Begin(packet);
            sawFrame = true;
            latestId = packet.FrameId;
        }
        else if (!active || packet.FrameId != frameId || packet.FragmentCount != count)
        {
            return null;
        }

        if (packet.Kind == DesktopPacketKind.Parity)
        {
            parity[packet.FragmentIndex] = packet.Payload;
        }
        else if (packet.Kind == DesktopPacketKind.Parity2)
        {
            parity2[packet.FragmentIndex] = packet.Payload;
        }
        else
        {
            var index = packet.FragmentIndex;
            if (!got[index])
            {
                got[index] = true;
                parts[index] = packet.Payload;
                received++;
            }
        }

        if (packet.IsKeyframe)
        {
            isKeyframe = true;
        }

        if (packet.Width != 0)
        {
            width = packet.Width;
        }

        if (packet.Height != 0)
        {
            height = packet.Height;
        }

        timestamp = packet.Timestamp;
        return Complete();
    }

    AssembledFrame? Complete()
    {
        Recover();
        if (received != count)
        {
            return null;
        }

        var payload = new byte[parts.Sum(part => part.Length)];
        var offset = 0;
        foreach (var part in parts)
        {
            part.CopyTo(payload, offset);
            offset += part.Length;
        }

        active = false;
        return new AssembledFrame
        {
            Id = frameId,
            IsKeyframe = isKeyframe,
            Width = width,
            Height = height,
            Timestamp = timestamp,
            Payload = payload,
        };
    }

    string Missing()
    {
        var holes = new List<int>();
        for (var index = 0; index < got.Length; index++)
        {
            if (!got[index])
            {
                holes.Add(index);
            }
        }

        return string.Join(',', holes);
    }

    void Recover()
    {
        var start = 0;
        while (start < count)
        {
            var end = Math.Min(start + DesktopPacket.FecGroup, count);
            var missing = -1;
            var holes = 0;
            for (var index = start; index < end; index++)
            {
                if (got[index])
                {
                    continue;
                }

                holes++;
                missing = index;
            }

            if (holes == 1 && parity.TryGetValue(start, out var spare) && Restore(spare, start, end, missing) is byte[] restored)
            {
                got[missing] = true;
                parts[missing] = restored;
                received++;
            }
            else if (holes == 1 && parity2.TryGetValue(start, out var mixed) && RestoreOne(mixed, start, end, missing) is byte[] fromSecond)
            {
                got[missing] = true;
                parts[missing] = fromSecond;
                received++;
            }
            else if (holes == 2 && parity.TryGetValue(start, out var first) && parity2.TryGetValue(start, out var second))
            {
                var pair = MissingPair(start, end);
                if (RestoreTwo(first, second, start, end, pair.A, pair.B) is (byte[] left, byte[] right))
                {
                    got[pair.A] = true;
                    got[pair.B] = true;
                    parts[pair.A] = left;
                    parts[pair.B] = right;
                    received += 2;
                }
            }

            start = end;
        }
    }

    byte[]? Restore(byte[] payload, int groupStart, int groupEnd, int missing)
    {
        if (payload.Length < 2)
        {
            return null;
        }

        var declared = (payload[0] << 8) | payload[1];
        var recovered = payload[2..];
        for (var index = groupStart; index < groupEnd; index++)
        {
            if (index == missing)
            {
                continue;
            }

            var part = parts[index];
            if (recovered.Length < part.Length)
            {
                var grown = new byte[part.Length];
                recovered.CopyTo(grown, 0);
                recovered = grown;
            }

            for (var offset = 0; offset < part.Length; offset++)
            {
                recovered[offset] ^= part[offset];
            }
        }

        return Trim(recovered, missing, declared);
    }

    (int A, int B) MissingPair(int groupStart, int groupEnd)
    {
        var first = -1;
        var second = -1;
        for (var index = groupStart; index < groupEnd; index++)
        {
            if (got[index])
            {
                continue;
            }

            if (first < 0)
            {
                first = index;
            }
            else
            {
                second = index;
            }
        }

        return (first, second);
    }

    byte[]? RestoreOne(byte[] payload, int groupStart, int groupEnd, int missing)
    {
        if (payload.Length < 2)
        {
            return null;
        }

        var declared = (payload[0] << 8) | payload[1];
        var mixed = payload[2..].ToArray();
        for (var index = groupStart; index < groupEnd; index++)
        {
            if (index == missing)
            {
                continue;
            }

            Gf256.XorMul(ref mixed, parts[index], Gf256.Exp[index - groupStart]);
        }

        var inverse = Gf256.Inv(Gf256.Exp[missing - groupStart]);
        for (var offset = 0; offset < mixed.Length; offset++)
        {
            mixed[offset] = Gf256.Mul(mixed[offset], inverse);
        }

        return Trim(mixed, missing, declared);
    }

    (byte[] Left, byte[] Right)? RestoreTwo(byte[] xor, byte[] mixed, int groupStart, int groupEnd, int leftIndex, int rightIndex)
    {
        if (xor.Length < 2 || mixed.Length < 2 || leftIndex < 0 || rightIndex < 0)
        {
            return null;
        }

        var declared = (xor[0] << 8) | xor[1];
        var sum = xor[2..].ToArray();
        var weighted = mixed[2..].ToArray();
        for (var index = groupStart; index < groupEnd; index++)
        {
            if (index == leftIndex || index == rightIndex)
            {
                continue;
            }

            XorInto(ref sum, parts[index]);
            Gf256.XorMul(ref weighted, parts[index], Gf256.Exp[index - groupStart]);
        }

        var leftCoef = Gf256.Exp[leftIndex - groupStart];
        var rightCoef = Gf256.Exp[rightIndex - groupStart];
        var denom = Gf256.Inv((byte)(leftCoef ^ rightCoef));
        var width = Math.Max(sum.Length, weighted.Length);
        var left = new byte[width];
        var right = new byte[width];
        for (var offset = 0; offset < width; offset++)
        {
            var p = offset < sum.Length ? sum[offset] : (byte)0;
            var q = offset < weighted.Length ? weighted[offset] : (byte)0;
            left[offset] = Gf256.Mul((byte)(q ^ Gf256.Mul(p, rightCoef)), denom);
            right[offset] = (byte)(p ^ left[offset]);
        }

        return (Trim(left, leftIndex, declared), Trim(right, rightIndex, declared));
    }

    static void XorInto(ref byte[] acc, byte[] part)
    {
        if (acc.Length < part.Length)
        {
            var grown = new byte[part.Length];
            acc.CopyTo(grown, 0);
            acc = grown;
        }

        for (var offset = 0; offset < part.Length; offset++)
        {
            acc[offset] ^= part[offset];
        }
    }

    byte[] Trim(byte[] recovered, int missing, int declared)
    {
        var length = missing == count - 1 ? Math.Min(declared, recovered.Length) : Math.Min(DesktopPacket.ShardSize, recovered.Length);
        return recovered[..length];
    }

    void Begin(DesktopPacket packet)
    {
        active = true;
        frameId = packet.FrameId;
        count = packet.FragmentCount;
        got = new bool[packet.FragmentCount];
        parts = new byte[packet.FragmentCount][];
        for (var index = 0; index < parts.Length; index++)
        {
            parts[index] = Array.Empty<byte>();
        }

        received = 0;
        parity.Clear();
        parity2.Clear();
        isKeyframe = packet.IsKeyframe;
        width = packet.Width;
        height = packet.Height;
        timestamp = packet.Timestamp;
    }

    public static bool Newer(uint incoming, uint current) => (int)(incoming - current) > 0;
}

/// <summary>
/// Input numbers a host already applied: the newest one and the 128 before it. An older number is refused,
/// so a sealed click or key recorded on the LAN cannot be sent again later in the same session.
/// </summary>
public sealed class InputWindow
{
    public const uint Size = 128;
    readonly bool[] seen = new bool[Size];
    bool started;
    uint top;

    public bool Accept(uint sequence)
    {
        if (!started)
        {
            started = true;
            top = sequence;
            Array.Clear(seen);
            seen[sequence % Size] = true;
            return true;
        }

        if (FrameAssembler.Newer(sequence, top))
        {
            var step = unchecked(sequence - top);
            if (step >= Size)
            {
                Array.Clear(seen);
            }
            else
            {
                for (var next = unchecked(top + 1); next != sequence; next = unchecked(next + 1))
                {
                    seen[next % Size] = false;
                }
            }

            top = sequence;
            seen[sequence % Size] = true;
            return true;
        }

        if (unchecked(top - sequence) >= Size || seen[sequence % Size])
        {
            return false;
        }

        seen[sequence % Size] = true;
        return true;
    }

    public void Reset()
    {
        started = false;
        top = 0;
        Array.Clear(seen);
    }
}

public static class VideoPayload
{
    public static byte[] Pack(IReadOnlyList<byte[]> parameterSets, byte[] sample)
    {
        var count = Math.Min(parameterSets.Count, 255);
        var size = 1 + sample.Length;
        for (var index = 0; index < count; index++)
        {
            size += 2 + Math.Min(parameterSets[index].Length, ushort.MaxValue);
        }

        var data = new byte[size];
        data[0] = (byte)count;
        var offset = 1;
        for (var index = 0; index < count; index++)
        {
            var set = parameterSets[index];
            var length = (ushort)Math.Min(set.Length, ushort.MaxValue);
            BinaryPrimitives.WriteUInt16BigEndian(data.AsSpan(offset), length);
            offset += 2;
            set.AsSpan(0, length).CopyTo(data.AsSpan(offset));
            offset += length;
        }

        sample.CopyTo(data.AsSpan(offset));
        return data;
    }

    public static (byte[][] Sets, byte[] Sample)? Unpack(byte[] data)
    {
        if (data.Length == 0)
        {
            return null;
        }

        var count = data[0];
        var offset = 1;
        var sets = new byte[count][];
        for (var index = 0; index < count; index++)
        {
            if (offset + 2 > data.Length)
            {
                return null;
            }

            var length = BinaryPrimitives.ReadUInt16BigEndian(data.AsSpan(offset));
            offset += 2;
            if (offset + length > data.Length)
            {
                return null;
            }

            sets[index] = data[offset..(offset + length)];
            offset += length;
        }

        return (sets, data[offset..]);
    }
}

static class Gf256
{
    public static readonly byte[] Exp = new byte[512];
    static readonly byte[] Log = new byte[256];

    static Gf256()
    {
        var value = 1;
        for (var index = 0; index < 255; index++)
        {
            Exp[index] = (byte)value;
            Log[value] = (byte)index;
            value <<= 1;
            if ((value & 0x100) != 0)
            {
                value ^= 0x11d;
            }
        }

        for (var index = 255; index < 512; index++)
        {
            Exp[index] = Exp[index - 255];
        }
    }

    public static byte Mul(byte left, byte right)
    {
        if (left == 0 || right == 0)
        {
            return 0;
        }

        return Exp[Log[left] + Log[right]];
    }

    public static byte Inv(byte value) => Exp[255 - Log[value]];

    public static void XorMul(ref byte[] acc, byte[] part, byte coef)
    {
        if (acc.Length < part.Length)
        {
            var grown = new byte[part.Length];
            acc.CopyTo(grown, 0);
            acc = grown;
        }

        for (var offset = 0; offset < part.Length; offset++)
        {
            acc[offset] ^= Mul(part[offset], coef);
        }
    }
}
