using System.Net;
using System.Net.Sockets;
using Nexus.DeviceDiscovery;
using Nexus.Identity;
using Nexus.FileTransfer;
using Nexus.Logging;
using Nexus.LocalNetworkDiscovery;
using Nexus.Pairing;
using Nexus.Protocol;
using Nexus.Support;
using Nexus.Transport;

namespace Nexus.Session;

// Deprecated. The WinUI app and the CLI talk to Nexus Core over NXS1.
// This type stays so the older protocol tests still compile. Do not call it from the app.
public sealed class NearbyNode : IAsyncDisposable
{
    private readonly IdentityStore store;
    private readonly PairingStore pairing;
    private readonly DeviceDiscoveryManager discovery;
    private readonly object stateGate = new();
    private readonly HashSet<Guid> busyDevices = new();
    private readonly Dictionary<Guid, CancelFlag> flags = new();
    private readonly Dictionary<Guid, ITransferLink> links = new();
    private TcpAcceptLoop? listener;
    private int handshakeInFlight;

    private NearbyNode(IdentityStore store)
    {
        this.store = store;
        Identity = store.Identity;
        pairing = new PairingStore(store.Paths.TrustFile);
        discovery = new DeviceDiscoveryManager(store.Identity, pairing);
        discovery.OnDevices = devices => DevicesHandler?.Invoke(devices);
    }

    public DeviceIdentity Identity { get; }
    public int ListeningPort { get; private set; }
    public string NetworkStatus { get; private set; } = "";
    public Func<PairingPrompt, Task<bool>>? PairingHandler { get; set; }
    public Func<IncomingOffer, Task<IncomingDecision>>? IncomingHandler { get; set; }
    public Action<TransferSnapshot>? ProgressHandler { get; set; }
    public Action<IReadOnlyList<NearbyDevice>>? DevicesHandler { get; set; }

    public static NearbyNode Create(string? home = null, string? keyTag = null)
    {
        var paths = string.IsNullOrWhiteSpace(home) ? AppPaths.Production() : new AppPaths(home);
        return new NearbyNode(new IdentityStore(paths, KeyTag.Current(keyTag)));
    }

    public async Task StartAsync(int? listenPort = null, bool discover = true, bool loopbackOnly = false, CancellationToken cancellationToken = default)
    {
        var address = loopbackOnly ? IPAddress.Loopback : IPAddress.Any;
        listener = new TcpAcceptLoop(Identity.Certificate, HandleIncomingAsync);
        await listener.StartAsync(address, listenPort ?? 0, cancellationToken);
        ListeningPort = listener.Port;
        NetworkStatus = NetworkProfile.Describe();
        NdLog.Write(LogCategory.Transport, NetworkStatus);
        if (discover && !loopbackOnly)
        {
            await discovery.StartAsync(ListeningPort, bluetooth: true);
        }
    }

    public async Task SendAsync(IReadOnlyList<string> files, NearbyDevice device, CancellationToken cancellationToken = default)
    {
        if (device.Trust == TrustState.Blocked)
        {
            throw NearbyException.Blocked();
        }

        if (TransportSelector.Select(device) != TransportKind.LocalNetwork || device.Lan?.Host is null || device.Lan.Port is null)
        {
            _ = new BluetoothTransport();
            NdLog.Write(LogCategory.Discovery, "Transport candidate: BLE");
            throw NearbyException.NoLocalNetwork();
        }

        NdLog.Write(LogCategory.Discovery, "Transport candidate: LAN");
        await SendAsync(files, device.Lan.Host, device.Lan.Port.Value, device.PublicKeyX963, device.DeviceName, loopbackOnly: false, cancellationToken);
    }

    public Task SendAsync(IReadOnlyList<string> files, string host, int port, bool loopbackOnly = false, CancellationToken cancellationToken = default) =>
        SendAsync(files, host, port, expectedPublicKey: null, peerName: host, loopbackOnly, cancellationToken);

    public void Cancel(Guid transferId)
    {
        ITransferLink? link;
        lock (stateGate)
        {
            flags.GetValueOrDefault(transferId)?.Cancel();
            links.TryGetValue(transferId, out link);
        }

        link?.Close();
    }

    public IReadOnlyList<TrustedDeviceRecord> TrustedDevices() => pairing.All();

    public void RemoveTrusted(Guid deviceId)
    {
        pairing.Remove(deviceId);
        discovery.Republish();
    }

    public void Block(Guid deviceId)
    {
        var record = pairing.All().FirstOrDefault(item => item.DeviceId == deviceId);
        if (record is not null)
        {
            pairing.Block(record.DeviceId, record.DeviceName, record.Platform, record.PublicKeyFingerprint, record.CertificateFingerprint);
        }

        discovery.Republish();
    }

    public void Rename(string name)
    {
        store.Rename(name);
        discovery.RefreshAdvertisement();
    }

    public async ValueTask DisposeAsync()
    {
        discovery.Dispose();
        if (listener is not null)
        {
            await listener.DisposeAsync();
        }

        store.Dispose();
    }

    private async Task SendAsync(
        IReadOnlyList<string> files,
        string host,
        int port,
        byte[]? expectedPublicKey,
        string peerName,
        bool loopbackOnly,
        CancellationToken cancellationToken)
    {
        NdLog.Write(LogCategory.Transport, "Connecting");
        var transport = new LocalNetworkTransport(host, port, Identity.Certificate, loopbackOnly);
        var flag = new CancelFlag();
        try
        {
            await transport.ConnectAsync(cancellationToken);
            var peer = await Handshake.InitiateAsync(
                transport,
                Identity,
                pairing,
                transport.RequirePeerCertificate(),
                expectedPublicKey,
                cancellationToken);
            Claim(peer.DeviceId);
            try
            {
                discovery.Republish();
                await FileTransferSession.SendAsync(
                    files,
                    string.IsNullOrEmpty(peer.DeviceName) ? peerName : peer.DeviceName,
                    transport,
                    flag,
                    snapshot =>
                    {
                        Track(snapshot.Id, transport, flag);
                        ProgressHandler?.Invoke(snapshot);
                    },
                    cancellationToken);
            }
            finally
            {
                Release(peer.DeviceId);
            }
        }
        finally
        {
            transport.Close();
        }
    }

    private async Task HandleIncomingAsync(TlsSession session)
    {
        if (Interlocked.CompareExchange(ref handshakeInFlight, 1, 0) != 0)
        {
            await session.DisposeAsync();
            return;
        }

        var channel = new FrameChannel(session.Stream);
        var flag = new CancelFlag();
        try
        {
            var peer = await Handshake.RespondAsync(
                channel,
                Identity,
                pairing,
                session.PeerCertificateDer,
                prompt => PairingHandler?.Invoke(prompt) ?? Task.FromResult(false),
                CancellationToken.None);
            Interlocked.Exchange(ref handshakeInFlight, 0);
            Claim(peer.DeviceId);
            try
            {
                discovery.Republish();
                NdLog.Write(LogCategory.Transport, "LAN connection ready");
                await FileTransferSession.ReceiveAsync(
                    channel,
                    peer,
                    flag,
                    snapshot =>
                    {
                        Track(snapshot.Id, channel, flag);
                        ProgressHandler?.Invoke(snapshot);
                    },
                    offer => IncomingHandler?.Invoke(offer) ?? Task.FromResult(new IncomingDecision { Accepted = false }),
                    FileTransferSession.DownloadsDirectory());
            }
            finally
            {
                Release(peer.DeviceId);
            }
        }
        catch (Exception exception)
        {
            Interlocked.Exchange(ref handshakeInFlight, 0);
            if (exception is not NearbyException { Error: NearbyError.Rejected })
            {
                NdLog.Write(LogCategory.Error, $"Incoming session ended: {exception.Message}");
            }
        }
        finally
        {
            channel.Close();
        }
    }

    private void Claim(Guid deviceId)
    {
        lock (stateGate)
        {
            if (!busyDevices.Add(deviceId))
            {
                throw NearbyException.Busy();
            }
        }
    }

    private void Release(Guid deviceId)
    {
        lock (stateGate)
        {
            busyDevices.Remove(deviceId);
        }
    }

    private void Track(Guid transferId, ITransferLink link, CancelFlag flag)
    {
        lock (stateGate)
        {
            links[transferId] = link;
            flags[transferId] = flag;
        }
    }
}

public static class NetworkProfile
{
    public static string Describe()
    {
        var address = LanAddress.Select();
        var endpoint = address?.ToString() ?? "no LAN address";
        var category = TryCategory();
        if (category == "Public")
        {
            return $"Network profile: Public. LAN {endpoint}. Windows Firewall blocks inbound TCP until you allow Nexus. mDNS is already allowed. The firewall stays on.";
        }

        if (category is "Private" or "Domain")
        {
            return $"Network profile: {category}. LAN {endpoint}. The first inbound file transfer asks Windows Firewall for permission. The firewall stays on.";
        }

        return $"LAN {endpoint}. If a Windows Firewall prompt appears, allow Nexus. The firewall stays on.";
    }

    private static string? TryCategory()
    {
        try
        {
            var type = Type.GetTypeFromCLSID(new Guid("DCB00C01-570F-4A9B-8D69-199FDBA5723B"));
            if (type is null)
            {
                return null;
            }

            dynamic manager = Activator.CreateInstance(type)!;
            foreach (dynamic connection in manager.GetNetworkConnections())
            {
                dynamic network = connection.GetNetwork();
                int category = (int)network.GetCategory();
                return category switch
                {
                    0 => "Public",
                    1 => "Private",
                    2 => "Domain",
                    _ => null,
                };
            }
        }
        catch (Exception)
        {
            return null;
        }

        return null;
    }
}
