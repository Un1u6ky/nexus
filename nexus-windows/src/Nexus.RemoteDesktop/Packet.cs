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
}

public sealed class DesktopPacket
{
    public const int HeaderSize = 28;
    public const int MaxPayload = 1400;
    public const int ShardSize = 1398;
    public const int FecGroup = 8;
    public const ushort KeyframeFlag = 1;
    public const ushort PictureFlag = 2;
    public const ushort NaturalScrollFlag = 4;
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
    public bool IsPicture => (Flags & PictureFlag) != 0;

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
        bytes[4] = 1;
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
        if (data.Length < HeaderSize || !data[..4].SequenceEqual(Magic) || data[4] != 1)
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

    public static DesktopPacket[] VideoPackets(uint session, uint frameId, uint timestamp, ushort width, ushort height, bool keyframe, byte[] payload, bool picture = false)
    {
        var chunks = Math.Max(1, (payload.Length + MaxPayload - 1) / MaxPayload);
        var safeCount = (ushort)Math.Min(chunks, ushort.MaxValue);
        var packets = new DesktopPacket[safeCount];
        var flags = (ushort)((keyframe ? KeyframeFlag : 0) | (picture ? PictureFlag : 0));
        var offset = 0;
        for (var index = 0; index < safeCount; index++)
        {
            var end = Math.Min(offset + MaxPayload, payload.Length);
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

    public static DesktopPacket[] ProtectedVideoPackets(uint session, uint frameId, uint timestamp, ushort width, ushort height, bool keyframe, byte[] payload)
    {
        var chunks = Math.Max(1, (payload.Length + ShardSize - 1) / ShardSize);
        var safeCount = (ushort)Math.Min(chunks, ushort.MaxValue);
        var video = new DesktopPacket[safeCount];
        var flags = keyframe ? KeyframeFlag : (ushort)0;
        var offset = 0;
        for (var index = 0; index < safeCount; index++)
        {
            var end = Math.Min(offset + ShardSize, payload.Length);
            var slice = offset < payload.Length ? payload[offset..end] : Array.Empty<byte>();
            video[index] = new DesktopPacket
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

        var packets = new List<DesktopPacket>(safeCount + (safeCount + FecGroup - 1) / FecGroup);
        var groupStart = 0;
        while (groupStart < video.Length)
        {
            var groupEnd = Math.Min(groupStart + FecGroup, video.Length);
            var group = video[groupStart..groupEnd];
            packets.AddRange(group);
            packets.Add(ParityPacket(group));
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
}

public sealed class AssembledFrame
{
    public required uint Id { get; init; }
    public required bool IsKeyframe { get; init; }
    public bool IsPicture { get; init; }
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
    bool isPicture;
    ushort width;
    ushort height;
    uint timestamp;
    Dictionary<int, byte[]> parity = new();

    public FrameAssembler()
    {
    }

    public uint? CurrentFrameId => active ? frameId : null;
    public bool ReplacedUnfinishedFrame { get; private set; }

    public AssembledFrame? Ingest(DesktopPacket packet)
    {
        if (packet.Kind is not DesktopPacketKind.Video and not DesktopPacketKind.Parity || packet.FragmentCount == 0 || packet.FragmentCount > 4096 || packet.FragmentIndex >= packet.FragmentCount)
        {
            return null;
        }

        ReplacedUnfinishedFrame = false;
        if (!sawFrame || Newer(packet.FrameId, latestId))
        {
            ReplacedUnfinishedFrame = active;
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

        if (packet.IsPicture)
        {
            isPicture = true;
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
            IsPicture = isPicture,
            Width = width,
            Height = height,
            Timestamp = timestamp,
            Payload = payload,
        };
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
        isKeyframe = packet.IsKeyframe;
        isPicture = packet.IsPicture;
        width = packet.Width;
        height = packet.Height;
        timestamp = packet.Timestamp;
    }

    public static bool Newer(uint incoming, uint current) => (int)(incoming - current) > 0;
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
