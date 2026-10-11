using System.Security.Cryptography;

namespace Nexus.SharedPointer;

static class PointerSeal
{
    public static readonly byte[] Mark = "NXSE"u8.ToArray();

    public static byte[] Announce(Guid id, int width, int height, byte[] publicKey)
    {
        var bytes = new byte[90];
        bytes[0] = (byte)'N';
        bytes[1] = (byte)'X';
        bytes[2] = (byte)'S';
        bytes[3] = (byte)'K';
        bytes[4] = 1;
        bytes[5] = (byte)(width >> 8);
        bytes[6] = (byte)width;
        bytes[7] = (byte)(height >> 8);
        bytes[8] = (byte)height;
        NetworkGuid.Write(id, bytes.AsSpan(9, 16));
        publicKey.AsSpan(0, 65).CopyTo(bytes.AsSpan(25));
        return bytes;
    }

    public static bool ReadAnnouncement(ReadOnlySpan<byte> data, out Guid id, out int width, out int height, out byte[] publicKey)
    {
        id = default;
        width = 0;
        height = 0;
        publicKey = Array.Empty<byte>();
        if (data.Length < 90 || data[0] != (byte)'N' || data[1] != (byte)'X' || data[2] != (byte)'S' || data[3] != (byte)'K' || data[4] != 1)
        {
            return false;
        }

        width = (data[5] << 8) | data[6];
        height = (data[7] << 8) | data[8];
        id = NetworkGuid.Read(data.Slice(9, 16));
        publicKey = data.Slice(25, 65).ToArray();
        return true;
    }

    public static byte[] Seal(byte[] key, byte[] packet)
    {
        var nonce = new byte[12];
        RandomNumberGenerator.Fill(nonce);
        var cipher = new byte[packet.Length];
        var tag = new byte[16];
        using var aes = new AesGcm(key, 16);
        aes.Encrypt(nonce, packet, cipher, tag, Mark);
        var output = new byte[4 + nonce.Length + cipher.Length + tag.Length];
        Mark.CopyTo(output, 0);
        nonce.CopyTo(output, 4);
        cipher.CopyTo(output, 16);
        tag.CopyTo(output, 16 + cipher.Length);
        return output;
    }

    public static bool TryOpen(IEnumerable<KeyValuePair<Guid, byte[]>> secrets, ReadOnlySpan<byte> data, out PointerPacket packet)
    {
        packet = default;
        foreach (var pair in secrets)
        {
            var plain = Open(pair.Value, data);
            if (plain is not null && PointerPacket.TryDecode(plain, out var opened) && opened.Id == pair.Key)
            {
                packet = opened;
                return true;
            }
        }

        return false;
    }

    public static byte[]? Open(byte[] key, ReadOnlySpan<byte> data)
    {
        if (data.Length < 4 + 12 + 16 || !data[..4].SequenceEqual(Mark))
        {
            return null;
        }

        var nonce = data.Slice(4, 12);
        var cipher = data.Slice(16, data.Length - 32);
        var tag = data.Slice(data.Length - 16, 16);
        var plain = new byte[cipher.Length];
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
