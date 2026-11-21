using System.Buffers.Binary;
using System.Security.Cryptography;

namespace Nexus.SharedPointer;

/// Version 2 of the pointer channel. The announcement `NXSK` carries a rotating id and the nonce of this run; a
/// computer seals what it sends to a peer with the key for that peer's nonce, so nothing recorded opens after the
/// peer restarts. Inside each sealed packet a counter that only grows stops a packet from being played twice.
static class PointerSeal
{
    public static readonly byte[] Mark = "NXSE"u8.ToArray();
    public const byte Version = 2;
    public const int NonceSize = 16;
    public const int AnnouncementSize = 25 + NonceSize;
    /// The counter and the 40-byte pointer packet.
    public const int PlainSize = 8 + PointerPacket.Size;
    public const int SealedSize = 4 + 12 + PlainSize + 16;

    public static byte[] Announce(Guid id, int width, int height, byte[] nonce)
    {
        var bytes = new byte[AnnouncementSize];
        "NXSK"u8.CopyTo(bytes);
        bytes[4] = Version;
        bytes[5] = (byte)(width >> 8);
        bytes[6] = (byte)width;
        bytes[7] = (byte)(height >> 8);
        bytes[8] = (byte)height;
        NetworkGuid.Write(id, bytes.AsSpan(9, 16));
        nonce.AsSpan(0, NonceSize).CopyTo(bytes.AsSpan(25));
        return bytes;
    }

    public static bool ReadAnnouncement(ReadOnlySpan<byte> data, out Guid id, out int width, out int height, out byte[] nonce)
    {
        id = default;
        width = 0;
        height = 0;
        nonce = Array.Empty<byte>();
        if (data.Length != AnnouncementSize || !data[..4].SequenceEqual("NXSK"u8) || data[4] != Version)
        {
            return false;
        }

        width = (data[5] << 8) | data[6];
        height = (data[7] << 8) | data[8];
        id = NetworkGuid.Read(data.Slice(9, 16));
        nonce = data.Slice(25, NonceSize).ToArray();
        return true;
    }

    /// The core's key context for packets sent to the computer whose announcement carried `nonce`.
    public static byte[] Context(byte[] nonce)
    {
        var context = new byte[Mark.Length + nonce.Length];
        Mark.CopyTo(context, 0);
        nonce.CopyTo(context, Mark.Length);
        return context;
    }

    public static byte[] Nonce() => RandomNumberGenerator.GetBytes(NonceSize);

    public static byte[] Seal(byte[] key, ulong counter, byte[] packet)
    {
        var plain = new byte[PlainSize];
        BinaryPrimitives.WriteUInt64BigEndian(plain, counter);
        packet.AsSpan(0, PointerPacket.Size).CopyTo(plain.AsSpan(8));
        var nonce = RandomNumberGenerator.GetBytes(12);
        var cipher = new byte[plain.Length];
        var tag = new byte[16];
        using var aes = new AesGcm(key, 16);
        aes.Encrypt(nonce, plain, cipher, tag, Mark);
        var output = new byte[SealedSize];
        Mark.CopyTo(output, 0);
        nonce.CopyTo(output, 4);
        cipher.CopyTo(output, 16);
        tag.CopyTo(output, 16 + cipher.Length);
        return output;
    }

    /// Opens with the key of the device the packet names, and takes it only when its counter is new.
    public static bool TryOpen(IEnumerable<KeyValuePair<Guid, byte[]>> keys, ReadOnlySpan<byte> data, PointerReplay replay, out PointerPacket packet)
    {
        packet = default;
        foreach (var pair in keys)
        {
            var plain = Open(pair.Value, data);
            if (plain is null || !PointerPacket.TryDecode(plain.AsSpan(8).ToArray(), out var opened) || opened.Id != pair.Key)
            {
                continue;
            }

            if (!replay.Fresh(pair.Key, BinaryPrimitives.ReadUInt64BigEndian(plain)))
            {
                return false;
            }

            packet = opened;
            return true;
        }

        return false;
    }

    public static byte[]? Open(byte[] key, ReadOnlySpan<byte> data)
    {
        if (key.Length != 32 || data.Length != SealedSize || !data[..4].SequenceEqual(Mark))
        {
            return null;
        }

        var nonce = data.Slice(4, 12);
        var cipher = data.Slice(16, PlainSize);
        var tag = data.Slice(16 + PlainSize, 16);
        var plain = new byte[PlainSize];
        try
        {
            using var aes = new AesGcm(key, 16);
            aes.Decrypt(nonce, cipher, tag, plain, Mark);
            return plain;
        }
        catch (CryptographicException)
        {
            return null;
        }
    }
}

/// The sender's counter: microseconds since 1970, and always more than the last one. It keeps growing across a
/// restart of the sender, so the receiver can keep one number per device for as long as it runs.
sealed class PointerCounter
{
    readonly object gate = new();
    ulong last;

    public ulong Next(DateTimeOffset? now = null)
    {
        var micros = (ulong)Math.Max(0, ((now ?? DateTimeOffset.UtcNow) - DateTimeOffset.UnixEpoch).Ticks / 10);
        lock (gate)
        {
            last = Math.Max(micros, last + 1);
            return last;
        }
    }
}

/// The receiver's side: the highest counter taken from each device. A packet that is not newer is dropped.
sealed class PointerReplay
{
    readonly object gate = new();
    readonly Dictionary<Guid, ulong> last = new();

    public bool Fresh(Guid id, ulong counter)
    {
        lock (gate)
        {
            if (last.TryGetValue(id, out var seen) && counter <= seen)
            {
                return false;
            }

            last[id] = counter;
            return true;
        }
    }
}
