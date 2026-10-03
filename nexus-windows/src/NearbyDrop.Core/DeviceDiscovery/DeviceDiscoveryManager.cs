using NearbyDrop.BluetoothDiscovery;
using NearbyDrop.Identity;
using NearbyDrop.LocalNetworkDiscovery;
using NearbyDrop.Logging;
using NearbyDrop.Pairing;
using NearbyDrop.Protocol;

namespace NearbyDrop.DeviceDiscovery;

public sealed class DeviceDiscoveryManager : IDisposable
{
    private readonly DeviceIdentity identity;
    private readonly PairingStore pairing;
    private readonly LanDiscovery lan;
    private readonly object gate = new();
    private readonly Dictionary<Guid, DiscoveredPeer> blePeers = new();
    private readonly Dictionary<Guid, DiscoveredPeer> lanPeers = new();
    private readonly HashSet<Guid> announced = new();
    private BleDiscovery? ble;

    public DeviceDiscoveryManager(DeviceIdentity identity, PairingStore pairing)
    {
        this.identity = identity;
        this.pairing = pairing;
        lan = new LanDiscovery(identity);
        lan.OnUpdate = ReplaceLan;
    }

    public Action<IReadOnlyList<NearbyDevice>>? OnDevices { get; set; }

    public async Task StartAsync(int port, bool bluetooth)
    {
        lan.Start(port);
        if (!bluetooth || ble is not null)
        {
            return;
        }

        var discovery = new BleDiscovery(identity);
        discovery.OnUpdate = ReplaceBle;
        ble = discovery;
        await discovery.StartAsync();
    }

    public void Stop()
    {
        ble?.Stop();
        lan.Stop();
    }

    public void RefreshAdvertisement() => lan.Publish();

    public void Republish() => Publish();

    public void Dispose()
    {
        Stop();
        ble?.Dispose();
        lan.Dispose();
    }

    private void ReplaceBle(IReadOnlyList<DiscoveredPeer> peers)
    {
        lock (gate)
        {
            blePeers.Clear();
            foreach (var peer in peers)
            {
                blePeers[peer.DeviceId] = peer;
            }
        }

        Publish();
    }

    private void ReplaceLan(IReadOnlyList<DiscoveredPeer> peers)
    {
        lock (gate)
        {
            lanPeers.Clear();
            foreach (var peer in peers)
            {
                lanPeers[peer.DeviceId] = peer;
            }
        }

        Publish();
    }

    private void Publish()
    {
        Dictionary<Guid, DiscoveredPeer> bleSnapshot;
        Dictionary<Guid, DiscoveredPeer> lanSnapshot;
        lock (gate)
        {
            bleSnapshot = new Dictionary<Guid, DiscoveredPeer>(blePeers);
            lanSnapshot = new Dictionary<Guid, DiscoveredPeer>(lanPeers);
        }

        var ids = new HashSet<Guid>(bleSnapshot.Keys);
        ids.UnionWith(lanSnapshot.Keys);
        var devices = ids
            .Select(id => Merge(id, bleSnapshot.GetValueOrDefault(id), lanSnapshot.GetValueOrDefault(id)))
            .Where(device => device is not null)
            .Cast<NearbyDevice>()
            .OrderBy(device => device.DeviceName, StringComparer.OrdinalIgnoreCase)
            .ToArray();
        var fresh = new List<NearbyDevice>();
        lock (gate)
        {
            foreach (var device in devices)
            {
                if (announced.Add(device.DeviceId))
                {
                    fresh.Add(device);
                }
            }

            announced.RemoveWhere(id => !ids.Contains(id));
        }

        foreach (var device in fresh)
        {
            NdLog.Write(LogCategory.Discovery, $"Found {device.DeviceName}");
            if (device.Transports.Contains(TransportKind.LocalNetwork))
            {
                NdLog.Write(LogCategory.Discovery, "Transport candidate: LAN");
            }
            else if (device.Transports.Contains(TransportKind.Bluetooth))
            {
                NdLog.Write(LogCategory.Discovery, "Transport candidate: BLE");
            }
        }

        OnDevices?.Invoke(devices);
    }

    private NearbyDevice? Merge(Guid id, DiscoveredPeer? blePeer, DiscoveredPeer? lanPeer)
    {
        if (blePeer is null && lanPeer is null)
        {
            return null;
        }

        var publicKey = lanPeer?.PublicKeyX963.Length > 0 ? lanPeer.PublicKeyX963 : blePeer?.PublicKeyX963 ?? Array.Empty<byte>();
        var fingerprint = publicKey.Length == 0 ? Array.Empty<byte>() : Signatures.Fingerprint(publicKey);
        var trust = fingerprint.Length == 0 ? TrustState.Unknown : pairing.Evaluate(id, fingerprint);
        var transports = new HashSet<TransportKind>();
        if (blePeer is not null)
        {
            transports.Add(TransportKind.Bluetooth);
        }

        if (lanPeer is not null)
        {
            transports.Add(TransportKind.LocalNetwork);
        }

        return new NearbyDevice
        {
            DeviceId = id,
            DeviceName = lanPeer?.DeviceName ?? blePeer?.DeviceName ?? "Device",
            Platform = lanPeer?.Platform ?? blePeer?.Platform ?? DevicePlatform.Macos,
            ProtocolVersion = lanPeer?.ProtocolVersion ?? blePeer?.ProtocolVersion ?? ProtocolConstants.Version,
            PublicKeyX963 = publicKey,
            Capabilities = lanPeer is { Capabilities.Count: > 0 } ? lanPeer.Capabilities : blePeer?.Capabilities ?? new List<Capability>(),
            Transports = transports,
            Lan = lanPeer?.Lan,
            Rssi = blePeer?.Rssi,
            Trust = trust,
            LastSeen = Max(lanPeer?.LastSeen, blePeer?.LastSeen),
        };
    }

    private static DateTimeOffset Max(DateTimeOffset? left, DateTimeOffset? right)
    {
        if (left is null)
        {
            return right ?? DateTimeOffset.UtcNow;
        }

        if (right is null)
        {
            return left.Value;
        }

        return left > right ? left.Value : right.Value;
    }
}
