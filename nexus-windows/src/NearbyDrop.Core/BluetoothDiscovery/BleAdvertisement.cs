using System.Buffers.Binary;
using NearbyDrop.DeviceDiscovery;
using NearbyDrop.Identity;
using NearbyDrop.Protocol;

namespace NearbyDrop.BluetoothDiscovery;

public static class BleAdvertisement
{
    public static byte[] EncodePresence(Guid deviceId, ushort capabilityBits)
    {
        var data = new byte[19];
        data[0] = ProtocolConstants.Version;
        BinaryPrimitives.WriteUInt16BigEndian(data.AsSpan(1), capabilityBits);
        WireUuid.GetBytes(deviceId).CopyTo(data.AsSpan(3));
        return data;
    }

    public static (byte Version, ushort CapabilityBits, Guid DeviceId)? DecodePresence(ReadOnlySpan<byte> data)
    {
        if (data.Length != 19 || data[0] != ProtocolConstants.Version)
        {
            return null;
        }

        var bits = BinaryPrimitives.ReadUInt16BigEndian(data.Slice(1, 2));
        var deviceId = WireUuid.FromBytes(data.Slice(3, 16));
        return (data[0], bits, deviceId);
    }

    public static byte[] EncodeInfo(DeviceIdentity identity)
    {
        var name = System.Text.Encoding.UTF8.GetBytes(WireText.TruncateUtf8(identity.DeviceName, ProtocolConstants.MaxDeviceNameBytes, "Windows"));
        if (name.Length > 255)
        {
            name = name.AsSpan(0, 255).ToArray();
        }

        var data = new byte[1 + 1 + 2 + 16 + 1 + name.Length + 1 + identity.PublicKeyX963.Length];
        var span = data.AsSpan();
        var offset = 0;
        span[offset++] = ProtocolConstants.Version;
        span[offset++] = (byte)identity.Platform;
        BinaryPrimitives.WriteUInt16BigEndian(span[offset..], CapabilityBits.Pack(identity.Capabilities));
        offset += 2;
        WireUuid.GetBytes(identity.DeviceId).CopyTo(span[offset..]);
        offset += 16;
        span[offset++] = (byte)name.Length;
        name.CopyTo(span[offset..]);
        offset += name.Length;
        span[offset++] = (byte)identity.PublicKeyX963.Length;
        identity.PublicKeyX963.CopyTo(span[offset..]);
        return data;
    }

    public static DiscoveredPeer? DecodeInfo(ReadOnlySpan<byte> data)
    {
        if (data.Length < 22)
        {
            return null;
        }

        try
        {
            var reader = new WireReader(data);
            var version = reader.UInt8();
            if (version != ProtocolConstants.Version)
            {
                return null;
            }

            var platformCode = reader.UInt8();
            if (!DevicePlatforms.TryFromCode(platformCode, out var platform))
            {
                return null;
            }

            var bits = reader.UInt16();
            var deviceId = WireUuid.FromBytes(reader.Take(16));
            var nameLength = reader.UInt8();
            var nameData = reader.Take(nameLength);
            var keyLength = reader.UInt8();
            var key = reader.Take(keyLength).ToArray();
            if (key.Length != 65 || key[0] != 0x04)
            {
                return null;
            }

            var name = System.Text.Encoding.UTF8.GetString(nameData);
            if (string.IsNullOrEmpty(name))
            {
                name = "Device";
            }

            return new DiscoveredPeer
            {
                DeviceId = deviceId,
                DeviceName = name,
                Platform = platform,
                ProtocolVersion = version,
                PublicKeyX963 = key,
                Capabilities = CapabilityBits.Unpack(bits).ToList(),
                Transports = new HashSet<TransportKind> { TransportKind.Bluetooth },
                LastSeen = DateTimeOffset.UtcNow,
            };
        }
        catch (ProtocolException)
        {
            return null;
        }
    }
}
