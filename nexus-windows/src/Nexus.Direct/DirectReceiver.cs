using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Security.Cryptography;

namespace Nexus.Direct;

/// A trusted PC can request a temporary connection through the existing presence service.
public sealed class DirectReceiver(NexusClient core, Func<string, CancellationToken, Task<bool>> approve, Func<Guid, Task<Guid>> host)
{
    readonly object gate = new();
    readonly CancellationTokenSource stop = new();
    Task worker = Task.CompletedTask;
    GattLocalCharacteristic? exchange;
    string? owner;
    Guid peer, attempt;
    bool pairing;
    bool refreshingPresence;
    int pairLimit;
    GattSession? pairSession;
    byte[] reply = [];
    byte[]? address;
    DateTime expires;
    DateTime nextWake;

    public async Task PublishAsync(GattLocalService service)
    {
        var result = await service.CreateCharacteristicAsync(DirectGattHost.Exchange, new GattLocalCharacteristicParameters
        {
            CharacteristicProperties = GattCharacteristicProperties.Read | GattCharacteristicProperties.Write,
            ReadProtectionLevel = GattProtectionLevel.Plain,
            WriteProtectionLevel = GattProtectionLevel.Plain,
        });
        lock (gate)
        {
            if (stop.IsCancellationRequested || result.Characteristic == null) return;
            exchange = result.Characteristic;
            exchange.ReadRequested += Read;
            exchange.WriteRequested += Write;
        }
    }

    async void Read(GattLocalCharacteristic sender, GattReadRequestedEventArgs args)
    {
        var deferral = args.GetDeferral();
        try
        {
            var request = await args.GetRequestAsync();
            if (request == null) return;
            lock (gate)
            {
                if (stop.IsCancellationRequested) return;
                Expire();
                var value = owner == null ? core.PresenceId().ToByteArray(bigEndian: true)
                    : owner == args.Session.DeviceId.Id ? reply : Array.Empty<byte>();
                request.RespondWithValue(CryptographicBuffer.CreateFromByteArray(value));
            }
        }
        catch (Exception) { /* Remote disconnected. */ }
        finally { deferral.Complete(); }
    }

    async void Write(GattLocalCharacteristic sender, GattWriteRequestedEventArgs args)
    {
        var deferral = args.GetDeferral();
        try
        {
            var request = await args.GetRequestAsync();
            if (request == null) return;
            CryptographicBuffer.CopyToByteArray(request.Value, out var packet);
            lock (gate)
            {
                if (stop.IsCancellationRequested) return;
                Expire();
                var session = args.Session.DeviceId.Id;
                if (request.Offset != 0 || (owner != null && owner != session) || !worker.IsCompleted)
                {
                    request.RespondWithProtocolError(0x0e);
                    return;
                }
                try
                {
                    Advance(session, packet);
                    if (pairing && pairSession == null)
                    {
                        pairSession = args.Session;
                        pairSession.SessionStatusChanged += PairStatusChanged;
                        if (pairSession.SessionStatus == GattSessionStatus.Closed) Reset();
                    }
                    request.Respond();
                }
                catch (Exception)
                {
                    Reset();
                    request.RespondWithProtocolError(0x0e);
                }
            }
        }
        catch (Exception) { /* Remote disconnected. */ }
        finally { deferral.Complete(); }
    }

    void PairStatusChanged(GattSession sender, GattSessionStatusChangedEventArgs change)
    {
        if (change.Status != GattSessionStatus.Closed) return;
        lock (gate)
        {
            if (sender == pairSession) Reset();
        }
    }

    void Advance(string session, byte[] packet)
    {
        if (owner == null)
        {
            if (packet.Length != 17) throw new InvalidOperationException();
            var seen = new Guid(packet.AsSpan(1), bigEndian: true);
            if (packet[0] is 0x17 or 0x18)
            {
                if (seen == core.PresenceId()) throw new InvalidOperationException();
                refreshingPresence = packet[0] == 0x18;
                attempt = core.BeginDirectPair(seen, false, refreshingPresence);
                pairing = true;
                pairLimit = 19;
                owner = session;
                expires = DateTime.UtcNow.AddSeconds(refreshingPresence ? 30 : 150);
                reply = [0x02];
                return;
            }
            if (packet[0] is not (0x11 or 0x14) || !DirectHotspot.Available) throw new InvalidOperationException();
            peer = core.ResolvePresence(seen);
            if (peer == seen) throw new InvalidOperationException();
            var trusted = core.Trusted().Single(d => d.Id == peer && d.Trust == NexusTrust.Trusted);
            core.NoteNearby(seen, trusted.Name, trusted.Platform, "");
            if (packet[0] == 0x14)
            {
                if (trusted.Platform == "windows" || !core.Devices().Any(d => d.Id == peer && !d.Lan) ||
                    DateTime.UtcNow < nextWake) throw new InvalidOperationException();
                nextWake = DateTime.UtcNow.AddSeconds(10);
                var target = peer;
                worker = Task.Run(async () =>
                {
                    using var timeout = CancellationTokenSource.CreateLinkedTokenSource(stop.Token);
                    timeout.CancelAfter(TimeSpan.FromSeconds(22));
                    if (await approve(trusted.Name, timeout.Token).WaitAsync(timeout.Token))
                        await host(target);
                });
                return;
            }
            if (trusted.Platform != "windows" || !Eligible(peer)) throw new InvalidOperationException();
            owner = session;
            expires = DateTime.UtcNow.AddSeconds(27);
            reply = [1];
            return;
        }
        if (pairing)
        {
            if (packet.Length == 0 || packet.Length > 129 || packet[0] != 0x20) throw new InvalidOperationException();
            pairLimit = Math.Max(pairLimit, packet.Length - 1);
            var (output, done) = core.PairDirect(attempt, packet[1..], pairLimit);
            if (done != Guid.Empty)
            {
                attempt = Guid.Empty;
                pairing = false;
                reply = [0x21];
                expires = DateTime.UtcNow.AddSeconds(5);
            }
            else
            {
                reply = [0x20, .. output];
                if (!refreshingPresence) expires = DateTime.UtcNow.AddSeconds(150);
            }
            return;
        }
        if (reply is [0x21] && packet is [0x20])
        {
            expires = DateTime.UtcNow.AddSeconds(5);
            return;
        }
        if (packet is [6, _, _, _, _] && reply is [4, ..] && address == null)
        {
            address = packet[1..];
            return;
        }
        if (packet.Length != 17 || packet[0] is not (1 or 3 or 5)) throw new InvalidOperationException();
        if (packet[0] == 1 && attempt == Guid.Empty) attempt = core.BeginDirectClient(peer);
        var next = core.DirectStep(attempt, packet);
        if (packet[0] == 3)
        {
            var name = core.Trusted().Single(d => d.Id == peer && d.Trust == NexusTrust.Trusted && d.Platform == "windows").Name;
            reply = [0x12];
            _ = ConfirmAsync(attempt, name, next);
        }
        else if (packet[0] == 5)
        {
            if (address == null || reply is not [4, ..] || !Eligible(peer)) throw new InvalidOperationException();
            var credentials = core.DirectCredentials(attempt);
            var (key, target, host) = (attempt, peer, address);
            attempt = Guid.Empty;
            Reset();
            worker = Task.Run(() => JoinAsync(key, target, host, credentials));
        }
        else reply = next;
    }

    bool Eligible(Guid id) => core.Devices().Any(d => d.Id == id && d.Platform == "windows" &&
        d.Trust == NexusTrust.Trusted && !d.Lan && !core.DirectActive(id));

    async Task ConfirmAsync(Guid key, string name, byte[] proof)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(stop.Token);
        timeout.CancelAfter(TimeSpan.FromSeconds(20));
        bool allowed;
        try { allowed = await approve(name, timeout.Token).WaitAsync(timeout.Token); }
        catch (Exception) { allowed = false; }
        lock (gate)
        {
            if (attempt != key || stop.IsCancellationRequested) return;
            if (allowed && DateTime.UtcNow < expires) reply = proof;
            else Reset();
        }
    }

    async Task JoinAsync(Guid key, Guid target, byte[] host, (string Ssid, string Password) credentials)
    {
        try
        {
            using var wifi = new TemporaryNetwork();
            if (!Eligible(target)) return;
            var local = await wifi.JoinAsync(credentials.Ssid, credentials.Password, host, stop.Token);
            stop.Token.ThrowIfCancellationRequested();
            using var pending = stop.Token.Register(() => core.CancelDirect(key));
            var connected = core.OpenDirect(key, local, host);
            try
            {
                while (core.DirectActive(connected)) await Task.Delay(500, stop.Token);
            }
            finally { core.CloseDirect(connected); }
        }
        catch (Exception) { /* The requester reports an unsuccessful connection. */ }
        finally { core.CancelDirect(key); }
    }

    void Expire()
    {
        if (owner != null && DateTime.UtcNow >= expires) Reset();
    }

    void Reset()
    {
        if (pairSession != null)
        {
            pairSession.SessionStatusChanged -= PairStatusChanged;
            pairSession = null;
        }
        if (attempt != Guid.Empty) core.CancelDirect(attempt);
        attempt = Guid.Empty;
        pairing = false;
        owner = null;
        address = null;
        reply = [];
    }

    public Task StopAsync()
    {
        lock (gate)
        {
            stop.Cancel();
            if (exchange != null)
            {
                exchange.ReadRequested -= Read;
                exchange.WriteRequested -= Write;
            }
            Reset();
            return worker;
        }
    }
}
