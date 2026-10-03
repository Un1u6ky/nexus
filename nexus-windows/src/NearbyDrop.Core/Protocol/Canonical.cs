using System.Buffers.Binary;
using System.Security.Cryptography;

namespace NearbyDrop.Protocol;

public static class Canonical
{
    public static byte[] HelloBytes(
        Guid deviceId,
        string deviceName,
        DevicePlatform platform,
        byte protocolVersion,
        ushort capabilityBits,
        ReadOnlySpan<byte> publicKeyX963,
        ReadOnlySpan<byte> nonce,
        ReadOnlySpan<byte> certificateFingerprint)
    {
        var name = System.Text.Encoding.UTF8.GetBytes(deviceName);
        var buffer = new byte[8 + 16 + 2 + name.Length + 1 + 1 + 2 + publicKeyX963.Length + nonce.Length + certificateFingerprint.Length];
        var span = buffer.AsSpan();
        "NX-HELLO"u8.CopyTo(span);
        var offset = 8;
        WireUuid.GetBytes(deviceId).CopyTo(span[offset..]);
        offset += 16;
        BinaryPrimitives.WriteUInt16BigEndian(span[offset..], (ushort)name.Length);
        offset += 2;
        name.CopyTo(span[offset..]);
        offset += name.Length;
        span[offset++] = (byte)platform;
        span[offset++] = protocolVersion;
        BinaryPrimitives.WriteUInt16BigEndian(span[offset..], capabilityBits);
        offset += 2;
        publicKeyX963.CopyTo(span[offset..]);
        offset += publicKeyX963.Length;
        nonce.CopyTo(span[offset..]);
        offset += nonce.Length;
        certificateFingerprint.CopyTo(span[offset..]);
        return buffer;
    }

    public static byte[] PairRequestBytes(Guid deviceId, ReadOnlySpan<byte> nonce)
    {
        var buffer = new byte[11 + 16 + nonce.Length];
        "NX-PAIR-REQ"u8.CopyTo(buffer);
        WireUuid.GetBytes(deviceId).CopyTo(buffer.AsSpan(11));
        nonce.CopyTo(buffer.AsSpan(27));
        return buffer;
    }

    public static byte[] PairResponseBytes(Guid deviceId, bool accepted, ReadOnlySpan<byte> nonce)
    {
        var buffer = new byte[11 + 16 + 1 + nonce.Length];
        "NX-PAIR-RES"u8.CopyTo(buffer);
        WireUuid.GetBytes(deviceId).CopyTo(buffer.AsSpan(11));
        buffer[27] = accepted ? (byte)1 : (byte)0;
        nonce.CopyTo(buffer.AsSpan(28));
        return buffer;
    }
}

public static class Signatures
{
    public static byte[] Sign(ECDsa key, ReadOnlySpan<byte> payload) =>
        key.SignData(payload, HashAlgorithmName.SHA256, DSASignatureFormat.IeeeP1363FixedFieldConcatenation);

    public static bool Verify(ReadOnlySpan<byte> publicKeyX963, ReadOnlySpan<byte> payload, ReadOnlySpan<byte> signature)
    {
        if (signature.Length != 64 || publicKeyX963.Length != 65 || publicKeyX963[0] != 0x04)
        {
            return false;
        }

        using var key = ImportX963(publicKeyX963);
        return key.VerifyData(payload, signature, HashAlgorithmName.SHA256, DSASignatureFormat.IeeeP1363FixedFieldConcatenation);
    }

    public static ECDsa ImportX963(ReadOnlySpan<byte> publicKeyX963)
    {
        if (publicKeyX963.Length != 65 || publicKeyX963[0] != 0x04)
        {
            throw NearbyException.Identity();
        }

        var parameters = new ECParameters
        {
            Curve = ECCurve.NamedCurves.nistP256,
            Q = new ECPoint
            {
                X = Pad32(publicKeyX963.Slice(1, 32)),
                Y = Pad32(publicKeyX963.Slice(33, 32)),
            },
        };
        return ECDsa.Create(parameters);
    }

    public static byte[] ExportX963(ECDsa key)
    {
        var parameters = key.ExportParameters(false);
        var point = new byte[65];
        point[0] = 0x04;
        Pad32(parameters.Q.X!).CopyTo(point.AsSpan(1));
        Pad32(parameters.Q.Y!).CopyTo(point.AsSpan(33));
        return point;
    }

    public static byte[] Fingerprint(ReadOnlySpan<byte> data)
    {
        var hash = SHA256.HashData(data);
        return hash;
    }

    private static byte[] Pad32(ReadOnlySpan<byte> value)
    {
        if (value.Length == 32)
        {
            return value.ToArray();
        }

        var padded = new byte[32];
        value.CopyTo(padded.AsSpan(32 - value.Length));
        return padded;
    }
}
