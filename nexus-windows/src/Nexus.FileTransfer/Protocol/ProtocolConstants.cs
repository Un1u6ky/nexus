namespace Nexus.Protocol;

public readonly record struct Capability(string RawValue)
{
    public static Capability FileTransfer => new("file-transfer");
    public static Capability FolderTransfer => new("folder-transfer");
    public static Capability Clipboard => new("clipboard");
    public static Capability Notifications => new("notifications");
    public static Capability RemoteControl => new("remote-control");

    public override string ToString() => RawValue;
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
}

public enum TransportKind
{
    LocalNetwork,
    Bluetooth,
    Internet,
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
