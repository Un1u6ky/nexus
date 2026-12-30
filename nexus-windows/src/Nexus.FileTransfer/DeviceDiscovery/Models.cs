using System.Linq;
using Nexus.Pairing;
using Nexus.Protocol;

namespace Nexus.DeviceDiscovery;

public sealed class LanService
{
    public required string Name { get; init; }
    public required string Type { get; init; }
    public required string Domain { get; init; }
    public string? Host { get; set; }
    public int? Port { get; set; }
}

public sealed class NearbyDevice
{
    public required Guid DeviceId { get; init; }
    public required string DeviceName { get; init; }
    public required DevicePlatform Platform { get; init; }
    public required int ProtocolVersion { get; init; }
    public required byte[] PublicKeyX963 { get; init; }
    public required IReadOnlyList<Capability> Capabilities { get; init; }
    public required IReadOnlySet<TransportKind> Transports { get; init; }
    public LanService? Lan { get; init; }
    public int? Rssi { get; init; }
    public required TrustState Trust { get; init; }
    public required DateTimeOffset LastSeen { get; init; }
    public bool Online { get; init; } = true;

    /// An iPad announces `phone-client`; its wire platform stays `ios`.
    public bool IsIPad => Platform == DevicePlatform.Ios && IsTablet;

    public bool IsTablet => (Platform is DevicePlatform.Ios or DevicePlatform.Android)
        && Capabilities.Any(item => item.RawValue == "phone-client");

    /// Segoe icon for the device row, as the Mac's platform marks: a laptop for a Mac, a PC for Windows,
    /// a monitor for Linux, and distinct marks for a tablet and a phone.
    public string Glyph => IsTablet ? "\uE70A" : Platform switch
    {
        DevicePlatform.Macos => "\uE7F8",
        DevicePlatform.Windows => "\uE977",
        DevicePlatform.Linux => "\uE7F4",
        DevicePlatform.Web => "\uE774",
        _ => "\uE8EA",
    };

    /// The device row dims the tile of an offline device, as the Mac greys it out.
    public double TileOpacity => Online ? 1 : 0.4;

    /// The green dot on the tile shows only while the device is online.
    public double OnlineDot => Online ? 1 : 0;

    /// Turns an English line into the window's language. The app sets it; the library has no strings table.
    public static Func<string, string> Translate { get; set; } = text => text;

    /// The second line of the device row, short as on the Mac tiles: the platform while online, Offline otherwise.
    public string Caption => Translate(Online ? PlatformLabel(Platform, IsIPad) : "Offline");

    public static string PlatformLabel(DevicePlatform platform, bool isIPad = false) => isIPad && platform == DevicePlatform.Ios ? "iPadOS" : platform switch
    {
        DevicePlatform.Macos => "Mac",
        DevicePlatform.Windows => "Windows",
        DevicePlatform.Linux => "Linux",
        DevicePlatform.Ios => "iOS",
        DevicePlatform.Android => "Android",
        DevicePlatform.Web => "Web",
        _ => platform.ToWire(),
    };

    public string Summary
    {
        get
        {
            var parts = new List<string> { IsIPad ? "ipados" : Platform.ToWire() };
            if (Transports.Contains(TransportKind.Direct))
            {
                parts.Add("Nexus Direct");
            }
            else if (Transports.Contains(TransportKind.LocalNetwork))
            {
                parts.Add("LAN");
            }

            if (Transports.Contains(TransportKind.Bluetooth))
            {
                parts.Add("BLE");
            }

            if (Trust == TrustState.Trusted)
            {
                parts.Add("Trusted");
            }

            if (Trust == TrustState.Blocked)
            {
                parts.Add("Blocked");
            }

            if (Capabilities.Count > 0)
            {
                parts.Add(string.Join(", ", Capabilities.Select(item => item.RawValue)));
            }

            parts.Add(Online ? "Online" : "Offline");
            return string.Join(" · ", parts);
        }
    }

    public bool CanTryDirect => Online && Trust != TrustState.Blocked &&
        (Platform == DevicePlatform.Macos || ((Platform is DevicePlatform.Android or DevicePlatform.Ios or DevicePlatform.Windows or DevicePlatform.Linux) && Trust == TrustState.Trusted)) &&
        Transports.Contains(TransportKind.Bluetooth) && !Transports.Contains(TransportKind.Direct) && Lan is null;

    public bool CanSendFiles
    {
        get
        {
            if (Trust == TrustState.Blocked || !Online)
            {
                return false;
            }

            if (CanTryDirect && Trust == TrustState.Trusted) return true;

            if (!Capabilities.Contains(Capability.FileTransfer))
            {
                return false;
            }

            var lan = Transports.Contains(TransportKind.LocalNetwork) && Lan?.Host is not null && Lan.Port is > 0;
            return lan || Transports.Contains(TransportKind.Direct);
        }
    }

    /// An unconfirmed device can be confirmed in a shared network or, without one, over Bluetooth.
    public bool CanConfirm => Online && Trust == TrustState.Unknown &&
        (CanSendFiles || Transports.Contains(TransportKind.Bluetooth));
}
