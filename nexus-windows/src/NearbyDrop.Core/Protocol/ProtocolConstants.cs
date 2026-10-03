namespace NearbyDrop.Protocol;

public static class ProtocolConstants
{
    public const byte Version = 1;
    public static ReadOnlySpan<byte> Magic => "NX01"u8;
    public const int HeaderLength = 12;
    public const int MaxControlPayload = 64 * 1024;
    public const int MaxChunkData = 64 * 1024;
    public const int ChunkHeaderLength = 32;
    public const int MaxPayload = ChunkHeaderLength + MaxChunkData;
    public const int MaxFilesPerTransfer = 64;
    public const long MaxFileBytes = 100L * 1024 * 1024 * 1024;
    public const int MaxDeviceNameBytes = 64;
    public const string ServiceType = "_nearbydrop._tcp";
    public const string ServiceDomain = "local";
    public const string BleServiceUuid = "6F3C2A91-8B14-4E7D-9A0C-5D1E8F2B4C70";
    public const string BleDeviceInfoUuid = "6F3C2A91-8B14-4E7D-9A0C-5D1E8F2B4C71";
}

public enum MessageType : ushort
{
    Hello = 1,
    PairRequest = 2,
    PairResponse = 3,
    DeviceInfo = 4,
    TransferRequest = 5,
    TransferAccept = 6,
    TransferReject = 7,
    FileMetadata = 8,
    FileChunk = 9,
    TransferComplete = 10,
    Error = 11,
    Cancel = 12,
}

public static class Timeouts
{
    public static readonly TimeSpan Handshake = TimeSpan.FromSeconds(10);
    public static readonly TimeSpan Pairing = TimeSpan.FromSeconds(120);
    public static readonly TimeSpan Accept = TimeSpan.FromSeconds(120);
    public static readonly TimeSpan Stall = TimeSpan.FromSeconds(30);
    public static readonly TimeSpan Verify = TimeSpan.FromSeconds(60);
}

public readonly record struct Capability(string RawValue)
{
    public static Capability FileTransfer => new("file-transfer");
    public static Capability FolderTransfer => new("folder-transfer");
    public static Capability Clipboard => new("clipboard");
    public static Capability Notifications => new("notifications");
    public static Capability RemoteControl => new("remote-control");

    public override string ToString() => RawValue;
}

public static class CapabilityBits
{
    public const ushort FileTransfer = 1 << 0;
    public const ushort FolderTransfer = 1 << 1;
    public const ushort Clipboard = 1 << 2;
    public const ushort Notifications = 1 << 3;
    public const ushort RemoteControl = 1 << 4;

    public static ushort Pack(IEnumerable<Capability> capabilities)
    {
        ushort bits = 0;
        foreach (var capability in capabilities)
        {
            bits |= capability.RawValue switch
            {
                "file-transfer" => FileTransfer,
                "folder-transfer" => FolderTransfer,
                "clipboard" => Clipboard,
                "notifications" => Notifications,
                "remote-control" => RemoteControl,
                _ => (ushort)0,
            };
        }

        return bits;
    }

    public static IReadOnlyList<Capability> Unpack(ushort bits)
    {
        var values = new List<Capability>(5);
        if ((bits & FileTransfer) != 0) values.Add(Capability.FileTransfer);
        if ((bits & FolderTransfer) != 0) values.Add(Capability.FolderTransfer);
        if ((bits & Clipboard) != 0) values.Add(Capability.Clipboard);
        if ((bits & Notifications) != 0) values.Add(Capability.Notifications);
        if ((bits & RemoteControl) != 0) values.Add(Capability.RemoteControl);
        return values;
    }
}

public enum DevicePlatform
{
    Macos = 1,
    Windows = 2,
    Linux = 3,
    Ios = 4,
    Android = 5,
}

public static class DevicePlatforms
{
    public static string ToWire(this DevicePlatform platform) => platform switch
    {
        DevicePlatform.Macos => "macos",
        DevicePlatform.Windows => "windows",
        DevicePlatform.Linux => "linux",
        DevicePlatform.Ios => "ios",
        DevicePlatform.Android => "android",
        _ => throw new ArgumentOutOfRangeException(nameof(platform)),
    };

    public static bool TryFromWire(string value, out DevicePlatform platform)
    {
        platform = value switch
        {
            "macos" => DevicePlatform.Macos,
            "windows" => DevicePlatform.Windows,
            "linux" => DevicePlatform.Linux,
            "ios" => DevicePlatform.Ios,
            "android" => DevicePlatform.Android,
            _ => 0,
        };
        return platform != 0;
    }

    public static bool TryFromCode(byte code, out DevicePlatform platform)
    {
        if (code is >= 1 and <= 5)
        {
            platform = (DevicePlatform)code;
            return true;
        }

        platform = default;
        return false;
    }
}

public enum TransportKind
{
    LocalNetwork,
    Bluetooth,
    Internet,
}
