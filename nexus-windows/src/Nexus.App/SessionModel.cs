using Nexus.DeviceDiscovery;
using Nexus.FileTransfer;
using Nexus.Pairing;
using Nexus.Protocol;
using System.Collections.ObjectModel;

namespace Nexus.App;

public sealed class SessionModel : IDisposable
{
    readonly Microsoft.UI.Dispatching.DispatcherQueue dispatcher;
    readonly object gate = new();
    readonly Queue<string> pendingNames = new();
    readonly Dictionary<Guid, string> fileNames = new();
    readonly System.Collections.Concurrent.ConcurrentDictionary<Guid, string> peerNames = new();
    NexusClient? client;
    BluetoothNearby? radio;
    NearbyDevice? selected;
    bool relayReady;
    bool disposed;

    public SessionModel(Microsoft.UI.Dispatching.DispatcherQueue dispatcher)
    {
        this.dispatcher = dispatcher;
    }

    public ObservableCollection<NearbyDevice> Devices { get; } = new();
    public ObservableCollection<TrustedDeviceRecord> Trusted { get; } = new();
    public ObservableCollection<string> Lines { get; } = new();
    public string StartupError { get; private set; } = "";
    public string StatusMessage { get; private set; } = "";
    public string NetworkStatus { get; private set; } = "";
    public string DeviceName { get; private set; } = "";
    readonly Dictionary<Guid, TransferSnapshot> transfers = new();
    public TransferSnapshot? ActiveTransfer => transfers.Values.FirstOrDefault(item => !item.Phase.IsTerminal()) ?? transfers.Values.LastOrDefault();
    public IReadOnlyList<TransferSnapshot> Transfers => transfers.Values.ToList();
    public event Action? Changed;
    public NearbyDevice? Selected => selected;
    public Func<PairingPrompt, Task<bool>>? PromptAsync { get; set; }
    public Func<IncomingOffer, Task<IncomingDecision>>? IncomingAsync { get; set; }

    string? saveDirectory;
    public string? SaveDirectory
    {
        get => saveDirectory;
        set
        {
            saveDirectory = value;
            if (!string.IsNullOrWhiteSpace(value))
            {
                try
                {
                    client?.SetSaveDirectory(value);
                }
                catch (NexusException exception)
                {
                    StatusMessage = exception.UserMessage;
                }
            }
        }
    }

    public Task StartAsync()
    {
        try
        {
            var data = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus");
            Directory.CreateDirectory(data);
            var save = string.IsNullOrWhiteSpace(saveDirectory)
                ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads")
                : saveDirectory;
            Directory.CreateDirectory(save);
            var core = new NexusClient(data, Environment.MachineName, save, false, false, false);
            core.Event += OnEvent;
            var port = core.Start();
            client = core;
            var identity = core.Identity();
            DeviceName = identity.Name;
            try
            {
                ApplyRelay(data);
            }
            catch (NexusException exception)
            {
                StatusMessage = exception.UserMessage;
            }
            NetworkStatus = relayReady ? $"Listening on port {port}. Off-network files use the relay." : $"Listening on port {port}";
            radio = new BluetoothNearby(core);
            radio.Start(identity.Id, identity.Name);
            Refresh();
            _ = PollAsync();
        }
        catch (Exception exception)
        {
            StartupError = exception is NexusException nexus ? nexus.UserMessage : "Nexus could not start.";
        }

        Changed?.Invoke();
        return Task.CompletedTask;
    }

    public void Select(NearbyDevice? device)
    {
        selected = device;
        Changed?.Invoke();
    }

    public void Rename(string name)
    {
        if (client is null || string.IsNullOrWhiteSpace(name))
        {
            return;
        }

        try
        {
            client.Rename(name.Trim());
            DeviceName = client.Identity().Name;
            radio?.Rename(client.Identity().Id, DeviceName);
        }
        catch (NexusException exception)
        {
            StatusMessage = exception.UserMessage;
        }

        Changed?.Invoke();
    }

    public Task SendAsync(IReadOnlyList<string> files)
    {
        if (client is null || selected is null)
        {
            return Task.CompletedTask;
        }

        if (!selected.CanSendFiles)
        {
            StatusMessage = "This device cannot receive files.";
            Changed?.Invoke();
            return Task.CompletedTask;
        }

        var core = client;
        var device = selected;
        foreach (var file in files)
        {
            var path = file;
            _ = Task.Run(() => SendOne(core, device, path));
        }

        return Task.CompletedTask;
    }

    void SendOne(NexusClient core, NearbyDevice device, string path)
    {
        try
        {
            lock (gate)
            {
                pendingNames.Enqueue(Path.GetFileName(path));
            }

            var peer = core.ConnectDevice(device.DeviceId);
            core.SendFile(path, peer);
            dispatcher.TryEnqueue(Refresh);
        }
        catch (Exception exception)
        {
            var message = exception is NexusException nexus ? nexus.UserMessage : "The file could not be sent.";
            dispatcher.TryEnqueue(() =>
            {
                StatusMessage = message;
                Changed?.Invoke();
            });
        }
    }

    public void CancelTransfer()
    {
        client?.Cancel();
    }

    public void CancelTransfer(Guid id)
    {
        client?.CancelTransfer(id);
    }

    public void RemoveTrusted(Guid deviceId)
    {
        try
        {
            client?.RemoveTrust(deviceId);
        }
        catch (NexusException exception)
        {
            StatusMessage = exception.UserMessage;
        }

        Refresh();
    }

    public void Block(Guid deviceId)
    {
        try
        {
            client?.Block(deviceId);
        }
        catch (NexusException exception)
        {
            StatusMessage = exception.UserMessage;
        }

        Refresh();
    }

    public void Dispose()
    {
        if (disposed)
        {
            return;
        }

        disposed = true;
        radio?.Dispose();
        client?.Dispose();
        client = null;
    }

    async Task PollAsync()
    {
        using var timer = new PeriodicTimer(TimeSpan.FromSeconds(1));
        while (!disposed && await timer.WaitForNextTickAsync())
        {
            dispatcher.TryEnqueue(Refresh);
        }
    }

    void ApplyRelay(string dataDirectory)
    {
        var fromEnv = Environment.GetEnvironmentVariable("NEXUS_RELAY");
        var file = Path.Combine(dataDirectory, "relay.txt");
        var fromFile = File.Exists(file) ? File.ReadAllText(file) : null;
        var text = (fromEnv ?? fromFile)?.Trim() ?? "";
        if (text.Length == 0 || client is null)
        {
            return;
        }

        client.SetRelay(text);
        relayReady = true;
    }

    void OnEvent(NexusEvent ev)
    {
        switch (ev)
        {
            case NexusEvent.PairingRequested pairing:
                var accepted = AskPairingAsync(new PairingPrompt
                {
                    DeviceId = pairing.Id,
                    DeviceName = pairing.Name,
                    Platform = pairing.Platform,
                    FingerprintHex = pairing.Fingerprint,
                }).GetAwaiter().GetResult();
                try
                {
                    client?.DecidePairing(pairing.Id, accepted);
                }
                catch (NexusException exception)
                {
                    Post(exception.UserMessage);
                }

                dispatcher.TryEnqueue(Refresh);
                break;
            case NexusEvent.TransferRequested incoming:
                Remember(incoming.TransferId, incoming.FileName);
                dispatcher.TryEnqueue(() =>
                {
                    transfers[incoming.TransferId] = Snapshot(incoming.TransferId, incoming.FileName, 0, (long)incoming.Bytes, 0, null, TransferPhase.WaitingForAcceptance, "Waiting", TransferDirection.Incoming);
                    Changed?.Invoke();
                });
                var decision = AskIncomingAsync(new IncomingOffer
                {
                    TransferId = incoming.TransferId,
                    PeerName = peerNames.GetValueOrDefault(incoming.PeerId, "Device"),
                    PeerId = incoming.PeerId,
                    Files = new[] { new IncomingFile { Filename = incoming.FileName, Size = (long)incoming.Bytes, MimeType = "application/octet-stream" } },
                }).GetAwaiter().GetResult();
                if (!string.IsNullOrWhiteSpace(decision.Directory))
                {
                    client?.SetSaveDirectory(decision.Directory);
                }

                try
                {
                    client?.DecideTransfer(incoming.TransferId, decision.Accepted);
                }
                catch (NexusException exception)
                {
                    Post(exception.UserMessage);
                }

                break;
            case NexusEvent.Progress progress:
                var file = NameFor(progress.Transfer.Id, progress.Transfer.FileName);
                dispatcher.TryEnqueue(() =>
                {
                    var direction = transfers.TryGetValue(progress.Transfer.Id, out var current) ? current.Direction : TransferDirection.Outgoing;
                    transfers[progress.Transfer.Id] = Snapshot(
                        progress.Transfer.Id,
                        file,
                        (long)progress.Transfer.BytesDone,
                        (long)progress.Transfer.BytesTotal,
                        progress.Transfer.SpeedBytesPerSecond,
                        progress.Transfer.EtaMilliseconds >= 0 ? progress.Transfer.EtaMilliseconds / 1000d : null,
                        TransferPhase.Transferring,
                        direction == TransferDirection.Incoming ? "Receiving" : "Sending",
                        direction);
                    Changed?.Invoke();
                });
                break;
            case NexusEvent.Completed completed:
                dispatcher.TryEnqueue(() => Finish(completed.TransferId, TransferPhase.Completed, "Completed"));
                break;
            case NexusEvent.Failed failed:
                dispatcher.TryEnqueue(() => Finish(failed.TransferId, TransferPhase.Failed, failed.Message));
                break;
            case NexusEvent.Cancelled cancelled:
                dispatcher.TryEnqueue(() => Finish(cancelled.TransferId, TransferPhase.Cancelled, "Cancelled"));
                break;
            case NexusEvent.Error error when error.Message.Length > 0:
                Post(error.Message);
                break;
            default:
                dispatcher.TryEnqueue(Refresh);
                break;
        }
    }

    void Finish(Guid id, TransferPhase phase, string status)
    {
        if (transfers.TryGetValue(id, out var transfer))
        {
            transfer.Phase = phase;
            transfer.StatusText = status;
            if (phase == TransferPhase.Completed)
            {
                transfer.BytesDone = transfer.BytesTotal;
            }
        }

        StatusMessage = phase == TransferPhase.Failed ? status : "";
        Changed?.Invoke();
        Refresh();
    }

    void Remember(Guid id, string name)
    {
        lock (gate)
        {
            fileNames[id] = name;
        }
    }

    string NameFor(Guid id, string advertised)
    {
        lock (gate)
        {
            if (!string.IsNullOrEmpty(advertised))
            {
                fileNames[id] = advertised;
                return advertised;
            }

            if (fileNames.TryGetValue(id, out var known) && known.Length > 0)
            {
                return known;
            }

            if (pendingNames.Count > 0)
            {
                var next = pendingNames.Dequeue();
                fileNames[id] = next;
                return next;
            }
        }

        return "File";
    }

    void Refresh()
    {
        if (client is null)
        {
            return;
        }

        try
        {
            var selectedId = selected?.DeviceId;
            var found = client.Devices().Select(Map).ToArray();
            Devices.Clear();
            foreach (var device in found)
            {
                Devices.Add(device);
                peerNames[device.DeviceId] = device.DeviceName;
            }

            selected = found.FirstOrDefault(device => device.DeviceId == selectedId);
            Trusted.Clear();
            foreach (var record in client.Trusted())
            {
                var match = found.FirstOrDefault(device => device.DeviceId == record.Id);
                Trusted.Add(new TrustedDeviceRecord
                {
                    DeviceId = record.Id,
                    DeviceName = record.Name,
                    Platform = match?.Platform ?? DevicePlatform.Windows,
                    PublicKeyFingerprint = DecodeHex(record.Fingerprint),
                    CertificateFingerprint = Array.Empty<byte>(),
                    State = record.Trust switch
                    {
                        NexusTrust.Trusted => TrustState.Trusted,
                        NexusTrust.Blocked => TrustState.Blocked,
                        _ => TrustState.Unknown,
                    },
                });
            }
        }
        catch (NexusException exception)
        {
            StatusMessage = exception.UserMessage;
        }

        Changed?.Invoke();
    }

    NearbyDevice Map(NexusDevice device)
    {
        var transports = new HashSet<TransportKind>();
        if (device.Host.Length > 0 && device.Port > 0)
        {
            transports.Add(TransportKind.LocalNetwork);
        }

        if (device.Bluetooth)
        {
            transports.Add(TransportKind.Bluetooth);
        }

        DevicePlatforms.TryFromWire(device.Platform, out var platform);
        return new NearbyDevice
        {
            DeviceId = device.Id,
            DeviceName = device.Name,
            Platform = platform,
            ProtocolVersion = 1,
            PublicKeyX963 = Array.Empty<byte>(),
            Capabilities = device.Capabilities.Select(item => new Capability(item)).ToArray(),
            Transports = transports,
            Lan = device.Host.Length == 0 ? null : new LanService
            {
                Name = device.Name,
                Type = "_nexus._tcp",
                Domain = "local.",
                Host = device.Host,
                Port = device.Port,
            },
            Trust = device.Trust switch
            {
                NexusTrust.Trusted => TrustState.Trusted,
                NexusTrust.Blocked => TrustState.Blocked,
                _ => TrustState.Unknown,
            },
            LastSeen = DateTimeOffset.UtcNow,
            Online = device.Online,
            TunnelReady = relayReady,
        };
    }

    void Post(string message) => dispatcher.TryEnqueue(() =>
    {
        Lines.Add(message);
        while (Lines.Count > 200)
        {
            Lines.RemoveAt(0);
        }

        StatusMessage = message;
        Changed?.Invoke();
    });

    Task<bool> AskPairingAsync(PairingPrompt prompt)
    {
        var completion = new TaskCompletionSource<bool>();
        dispatcher.TryEnqueue(async () =>
        {
            if (PromptAsync is null)
            {
                completion.TrySetResult(false);
                return;
            }

            completion.TrySetResult(await PromptAsync(prompt));
        });
        return completion.Task;
    }

    Task<IncomingDecision> AskIncomingAsync(IncomingOffer offer)
    {
        var completion = new TaskCompletionSource<IncomingDecision>();
        dispatcher.TryEnqueue(async () =>
        {
            if (IncomingAsync is null)
            {
                completion.TrySetResult(new IncomingDecision { Accepted = false });
                return;
            }

            completion.TrySetResult(await IncomingAsync(offer));
        });
        return completion.Task;
    }

    static TransferSnapshot Snapshot(Guid id, string file, long done, long total, double speed, double? eta, TransferPhase phase, string status, TransferDirection direction) => new()
    {
        Id = id,
        PeerName = "",
        Direction = direction,
        FileName = file,
        BytesDone = done,
        BytesTotal = total,
        Phase = phase,
        SpeedBytesPerSecond = speed,
        EtaSeconds = eta,
        StatusText = status,
    };

    static byte[] DecodeHex(string hex)
    {
        if (hex.Length == 0 || hex.Length % 2 != 0)
        {
            return Array.Empty<byte>();
        }

        try
        {
            return Convert.FromHexString(hex);
        }
        catch (FormatException)
        {
            return Array.Empty<byte>();
        }
    }
}
