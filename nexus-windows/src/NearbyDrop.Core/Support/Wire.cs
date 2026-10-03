using System.Buffers.Binary;
using System.Text;

namespace NearbyDrop.Protocol;

public static class WireUuid
{
    public static Guid Parse(string text)
    {
        if (!Guid.TryParse(text, out var id))
        {
            throw ProtocolException.Malformed("uuid");
        }

        return id;
    }

    public static bool TryParse(string text, out Guid id) => Guid.TryParse(text, out id);

    public static string Format(Guid id) => id.ToString("D").ToLowerInvariant();

    public static byte[] GetBytes(Guid id)
    {
        var bytes = new byte[16];
        if (!id.TryWriteBytes(bytes, bigEndian: true, out _))
        {
            throw ProtocolException.Malformed("uuid");
        }

        return bytes;
    }

    public static Guid FromBytes(ReadOnlySpan<byte> bytes)
    {
        if (bytes.Length != 16)
        {
            throw ProtocolException.Malformed("uuid");
        }

        return new Guid(bytes, bigEndian: true);
    }
}

public static class WireText
{
    public static string TruncateUtf8(string value, int maxBytes, string fallback)
    {
        var data = Encoding.UTF8.GetBytes(value);
        var length = Math.Min(data.Length, maxBytes);
        while (length > 0 && !Utf8Valid(data.AsSpan(0, length)))
        {
            length--;
        }

        var text = length == 0 ? "" : Encoding.UTF8.GetString(data, 0, length);
        return string.IsNullOrEmpty(text) ? fallback : text;
    }

    private static bool Utf8Valid(ReadOnlySpan<byte> data)
    {
        try
        {
            _ = Encoding.UTF8.GetString(data);
            return Encoding.UTF8.GetByteCount(Encoding.UTF8.GetString(data)) == data.Length
                || Encoding.UTF8.GetString(data).Length >= 0 && !HasReplacement(data);
        }
        catch (ArgumentException)
        {
            return false;
        }
    }

    private static bool HasReplacement(ReadOnlySpan<byte> data)
    {
        var text = Encoding.UTF8.GetString(data);
        var roundTrip = Encoding.UTF8.GetBytes(text);
        return !roundTrip.AsSpan().SequenceEqual(data);
    }
}

public static class Hex
{
    public static string Encode(ReadOnlySpan<byte> data) => Convert.ToHexString(data).ToLowerInvariant();

    public static byte[]? Decode(string text)
    {
        var trimmed = text.Trim();
        if (trimmed.Length % 2 != 0)
        {
            return null;
        }

        try
        {
            return Convert.FromHexString(trimmed);
        }
        catch (FormatException)
        {
            return null;
        }
    }
}

public static class Bytes
{
    public static bool FixedTimeEquals(ReadOnlySpan<byte> left, ReadOnlySpan<byte> right)
    {
        if (left.Length != right.Length)
        {
            return false;
        }

        return CryptographicOperationsEquals(left, right);
    }

    private static bool CryptographicOperationsEquals(ReadOnlySpan<byte> left, ReadOnlySpan<byte> right) =>
        System.Security.Cryptography.CryptographicOperations.FixedTimeEquals(left, right);

    public static byte[] Random(int count)
    {
        var data = new byte[count];
        System.Security.Cryptography.RandomNumberGenerator.Fill(data);
        return data;
    }

    public static void WriteUInt16(Span<byte> destination, ushort value) => BinaryPrimitives.WriteUInt16BigEndian(destination, value);

    public static void WriteUInt32(Span<byte> destination, uint value) => BinaryPrimitives.WriteUInt32BigEndian(destination, value);

    public static void WriteUInt64(Span<byte> destination, ulong value) => BinaryPrimitives.WriteUInt64BigEndian(destination, value);
}

public ref struct WireReader
{
    private readonly ReadOnlySpan<byte> data;
    private int offset;

    public WireReader(ReadOnlySpan<byte> data)
    {
        this.data = data;
        offset = 0;
    }

    public int Remaining => data.Length - offset;

    public ReadOnlySpan<byte> Take(int count)
    {
        if (count < 0 || Remaining < count)
        {
            throw ProtocolException.Malformed("truncated payload");
        }

        var slice = data.Slice(offset, count);
        offset += count;
        return slice;
    }

    public byte UInt8() => Take(1)[0];

    public ushort UInt16() => BinaryPrimitives.ReadUInt16BigEndian(Take(2));

    public uint UInt32() => BinaryPrimitives.ReadUInt32BigEndian(Take(4));

    public ulong UInt64() => BinaryPrimitives.ReadUInt64BigEndian(Take(8));
}

public static class ByteFormat
{
    public static string Format(long bytes)
    {
        var value = (double)bytes;
        if (bytes < 1_000)
        {
            return $"{bytes} B";
        }

        if (bytes < 1_000_000)
        {
            return $"{value / 1_000:0.0} KB";
        }

        if (bytes < 1_000_000_000)
        {
            return $"{value / 1_000_000:0.0} MB";
        }

        return $"{value / 1_000_000_000:0.00} GB";
    }

    public static string FormatSpeed(double bytesPerSecond) => $"{Format((long)bytesPerSecond)}/s";

    public static string FormatEta(double? seconds)
    {
        if (seconds is null || double.IsNaN(seconds.Value) || double.IsInfinity(seconds.Value))
        {
            return "—";
        }

        var rounded = Math.Max(0, (int)Math.Round(seconds.Value));
        if (rounded < 60)
        {
            return $"{rounded} sec";
        }

        var minutes = rounded / 60;
        var rest = rounded % 60;
        return rest == 0 ? $"{minutes} min" : $"{minutes} min {rest} sec";
    }
}
