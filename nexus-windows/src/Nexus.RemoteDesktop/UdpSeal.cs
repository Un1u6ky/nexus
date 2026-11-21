using System.Security.Cryptography;

namespace Nexus.RemoteDesktop;

static class UdpSeal
{
    public static byte[] Seal(byte[] key, byte[] extra, byte[] plain)
    {
        var nonce = new byte[12];
        RandomNumberGenerator.Fill(nonce);
        var cipher = new byte[plain.Length];
        var tag = new byte[16];
        using var aes = new AesGcm(key, 16);
        aes.Encrypt(nonce, plain, cipher, tag, extra);
        var output = new byte[nonce.Length + cipher.Length + tag.Length];
        nonce.CopyTo(output, 0);
        cipher.CopyTo(output, nonce.Length);
        tag.CopyTo(output, nonce.Length + cipher.Length);
        return output;
    }

    public static byte[]? Open(byte[] key, byte[] extra, byte[] sealedBytes)
    {
        if (key.Length != 32 || sealedBytes.Length < 28)
        {
            return null;
        }

        var nonce = sealedBytes.AsSpan(0, 12);
        var cipher = sealedBytes.AsSpan(12, sealedBytes.Length - 28);
        var tag = sealedBytes.AsSpan(sealedBytes.Length - 16, 16);
        var plain = new byte[cipher.Length];
        try
        {
            using var aes = new AesGcm(key, 16);
            aes.Decrypt(nonce, cipher, tag, plain, extra);
            return plain;
        }
        catch (CryptographicException)
        {
            return null;
        }
    }
}

static class DesktopGuard
{
    public static DesktopPacket Protect(DesktopPacket packet, byte[]? key)
    {
        if (key is not { Length: 32 } || Clear(packet.Kind))
        {
            return packet;
        }

        var header = new byte[DesktopPacket.HeaderSize];
        packet.WriteHeader(header);
        return Copy(packet, UdpSeal.Seal(key, header, packet.Payload));
    }

    public static DesktopPacket? Reveal(DesktopPacket packet, byte[]? key)
    {
        if (Clear(packet.Kind))
        {
            return packet;
        }

        if (key is not { Length: 32 })
        {
            return null;
        }

        var header = new byte[DesktopPacket.HeaderSize];
        packet.WriteHeader(header);
        var plain = UdpSeal.Open(key, header, packet.Payload);
        return plain is null ? null : Copy(packet, plain);
    }

    public static bool Clear(DesktopPacketKind kind) => kind is DesktopPacketKind.Hello or DesktopPacketKind.Challenge or DesktopPacketKind.Reject or DesktopPacketKind.Probe or DesktopPacketKind.Present;

    public static DesktopPacket WithSession(DesktopPacket packet, uint session) => new()
    {
        Kind = packet.Kind,
        Flags = packet.Flags,
        Session = session,
        FrameId = packet.FrameId,
        FragmentIndex = packet.FragmentIndex,
        FragmentCount = packet.FragmentCount,
        Timestamp = packet.Timestamp,
        Width = packet.Width,
        Height = packet.Height,
        Payload = packet.Payload,
    };

    static DesktopPacket Copy(DesktopPacket packet, byte[] payload) => new()
    {
        Kind = packet.Kind,
        Flags = packet.Flags,
        Session = packet.Session,
        FrameId = packet.FrameId,
        FragmentIndex = packet.FragmentIndex,
        FragmentCount = packet.FragmentCount,
        Timestamp = packet.Timestamp,
        Width = packet.Width,
        Height = packet.Height,
        Payload = payload,
    };
}

/// The key of one screen session: the core's HKDF of the pair key with "NXRD", the viewer's nonce, and the host's.
static class DesktopHandshake
{
    public static byte[] Context(byte[] viewerNonce, byte[] hostNonce)
    {
        var context = new byte[4 + viewerNonce.Length + hostNonce.Length];
        "NXRD"u8.CopyTo(context);
        viewerNonce.CopyTo(context, 4);
        hostNonce.CopyTo(context, 4 + viewerNonce.Length);
        return context;
    }

    public static byte[] Nonce() => RandomNumberGenerator.GetBytes(DesktopPacket.NonceSize);

    /// A hello: the viewer's rotating id as 36 characters, then its nonce.
    public static byte[] Hello(Guid id, byte[] nonce)
    {
        var text = System.Text.Encoding.ASCII.GetBytes(id.ToString("D"));
        var payload = new byte[text.Length + nonce.Length];
        text.CopyTo(payload, 0);
        nonce.CopyTo(payload, text.Length);
        return payload;
    }

    public static bool ReadHello(byte[] payload, out Guid id, out byte[] nonce)
    {
        id = Guid.Empty;
        nonce = Array.Empty<byte>();
        if (payload.Length != 36 + DesktopPacket.NonceSize || !Guid.TryParseExact(System.Text.Encoding.ASCII.GetString(payload, 0, 36), "D", out id))
        {
            return false;
        }

        nonce = payload[36..];
        return true;
    }
}
