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
    public bool TunnelReady { get; init; }

    public string Summary
    {
        get
        {
            var parts = new List<string> { Platform.ToWire() };
            if (Transports.Contains(TransportKind.LocalNetwork))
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
            parts.Add(DeviceId.ToString());
            return string.Join(" · ", parts);
        }
    }

    public bool CanSendFiles
    {
        get
        {
            if (Trust == TrustState.Blocked || !Online)
            {
                return false;
            }

            if (!Capabilities.Contains(Capability.FileTransfer))
            {
                return false;
            }

            var lan = Transports.Contains(TransportKind.LocalNetwork) && Lan?.Host is not null && Lan.Port is > 0;
            var tunnel = Transports.Contains(TransportKind.Bluetooth) && TunnelReady;
            return lan || tunnel;
        }
    }
}

public sealed class DiscoveredPeer
{
    public required Guid DeviceId { get; init; }
    public required string DeviceName { get; set; }
    public required DevicePlatform Platform { get; set; }
    public required int ProtocolVersion { get; set; }
    public required byte[] PublicKeyX963 { get; set; }
    public required List<Capability> Capabilities { get; set; }
    public required HashSet<TransportKind> Transports { get; set; }
    public LanService? Lan { get; set; }
    public int? Rssi { get; set; }
    public DateTimeOffset LastSeen { get; set; }
}

public static class TransportSelector
{
    public static TransportKind? Select(NearbyDevice device)
    {
        if (device.Transports.Contains(TransportKind.LocalNetwork) && device.Lan?.Host is not null && device.Lan.Port is > 0)
        {
            return TransportKind.LocalNetwork;
        }

        return null;
    }
}
