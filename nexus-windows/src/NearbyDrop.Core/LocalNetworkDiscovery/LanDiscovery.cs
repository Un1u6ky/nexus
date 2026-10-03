using NearbyDrop.DeviceDiscovery;
using NearbyDrop.Identity;
using NearbyDrop.Logging;
using NearbyDrop.Protocol;

namespace NearbyDrop.LocalNetworkDiscovery;

public sealed class LanDiscovery : IDisposable
{
    private readonly DeviceIdentity identity;
    private readonly DnsSdAdvertiser advertiser = new();
    private readonly DnsSdBrowser browser;
    private readonly object gate = new();
    private readonly Dictionary<Guid, DiscoveredPeer> peers = new();
    private Timer? sweep;
    private int port;

    public LanDiscovery(DeviceIdentity identity)
    {
        this.identity = identity;
        browser = new DnsSdBrowser(OnFound, OnLost);
    }

    public Action<IReadOnlyList<DiscoveredPeer>>? OnUpdate { get; set; }

    public void Start(int listenPort)
    {
        port = listenPort;
        Publish();
        browser.Start(LanAddress.InterfaceIndex() ?? 0);
        sweep = new Timer(_ => Expire(), null, TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(10));
    }

    public void Publish()
    {
        var address = LanAddress.Select();
        if (address is null || port == 0)
        {
            NdLog.Write(LogCategory.Error, "No local network address to advertise");
            return;
        }

        var text = new Dictionary<string, string>
        {
            ["id"] = WireUuid.Format(identity.DeviceId),
            ["name"] = WireText.TruncateUtf8(identity.DeviceName, 40, "Windows"),
            ["ver"] = "1",
            ["os"] = identity.Platform.ToWire(),
            ["caps"] = string.Join(',', identity.Capabilities.Select(item => item.RawValue)),
            ["pk"] = Convert.ToBase64String(identity.PublicKeyX963),
            ["fp"] = Hex.Encode(identity.PublicKeyFingerprint),
            ["port"] = port.ToString(),
        };
        try
        {
            advertiser.Publish(identity.DeviceName, port, text, address);
        }
        catch (Exception exception)
        {
            NdLog.Write(LogCategory.Error, $"mDNS publish failed ({exception.Message})");
        }
    }

    public void Stop()
    {
        sweep?.Dispose();
        sweep = null;
        browser.Stop();
        advertiser.Stop();
    }

    public void Dispose() => Stop();

    private void OnFound(DiscoveredService service)
    {
        if (!service.Text.TryGetValue("id", out var idText) || !WireUuid.TryParse(idText, out var deviceId))
        {
            return;
        }

        if (deviceId == identity.DeviceId)
        {
            return;
        }

        if (!int.TryParse(service.Text.GetValueOrDefault("ver"), out var version) || version != ProtocolConstants.Version)
        {
            return;
        }

        if (!service.Text.TryGetValue("os", out var os) || !DevicePlatforms.TryFromWire(os, out var platform))
        {
            return;
        }

        if (!service.Text.TryGetValue("pk", out var pkText))
        {
            return;
        }

        byte[] publicKey;
        try
        {
            publicKey = Convert.FromBase64String(pkText);
        }
        catch (FormatException)
        {
            return;
        }

        if (publicKey.Length != 65)
        {
            return;
        }

        var capabilities = (service.Text.GetValueOrDefault("caps") ?? "")
            .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Select(item => new Capability(item))
            .ToList();
        var announcedPort = int.TryParse(service.Text.GetValueOrDefault("port"), out var textPort) ? textPort : service.Port;
        var host = service.Address ?? service.Host;
        var peer = new DiscoveredPeer
        {
            DeviceId = deviceId,
            DeviceName = service.Text.GetValueOrDefault("name") ?? service.InstanceName,
            Platform = platform,
            ProtocolVersion = version,
            PublicKeyX963 = publicKey,
            Capabilities = capabilities,
            Transports = new HashSet<TransportKind> { TransportKind.LocalNetwork },
            Lan = new LanService
            {
                Name = service.InstanceName,
                Type = ProtocolConstants.ServiceType,
                Domain = ProtocolConstants.ServiceDomain,
                Host = string.IsNullOrWhiteSpace(host) ? null : host,
                Port = announcedPort > 0 ? announcedPort : null,
            },
            LastSeen = DateTimeOffset.UtcNow,
        };
        var changed = false;
        lock (gate)
        {
            if (peers.TryGetValue(deviceId, out var previous)
                && previous.DeviceName == peer.DeviceName
                && previous.Lan?.Host == peer.Lan?.Host
                && previous.Lan?.Port == peer.Lan?.Port)
            {
                previous.LastSeen = peer.LastSeen;
            }
            else
            {
                peers[deviceId] = peer;
                changed = true;
            }
        }

        if (!changed)
        {
            return;
        }

        if (peer.Lan?.Host is not null && peer.Lan.Port is not null)
        {
            NdLog.Write(LogCategory.Discovery, $"LAN endpoint: {peer.Lan.Host}:{peer.Lan.Port}");
        }

        PublishSnapshot();
    }

    private void OnLost(string instanceName)
    {
        var removed = false;
        lock (gate)
        {
            var id = peers.FirstOrDefault(pair => string.Equals(pair.Value.Lan?.Name, instanceName, StringComparison.OrdinalIgnoreCase)).Key;
            if (id != Guid.Empty && peers.Remove(id))
            {
                removed = true;
            }
        }

        if (removed)
        {
            PublishSnapshot();
        }
    }

    private void Expire()
    {
        var cutoff = DateTimeOffset.UtcNow.AddSeconds(-30);
        var removed = false;
        lock (gate)
        {
            foreach (var id in peers.Where(pair => pair.Value.LastSeen < cutoff).Select(pair => pair.Key).ToArray())
            {
                peers.Remove(id);
                removed = true;
            }
        }

        if (removed)
        {
            PublishSnapshot();
        }
    }

    private void PublishSnapshot()
    {
        DiscoveredPeer[] snapshot;
        lock (gate)
        {
            snapshot = peers.Values.ToArray();
        }

        OnUpdate?.Invoke(snapshot);
    }
}
