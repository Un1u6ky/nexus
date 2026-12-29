using System.Text;
using Nexus.Battery;
using Nexus.DeviceContext;
using Nexus.DeviceDiscovery;
using Nexus.FindDevice;
using Nexus.FileTransfer;
using Nexus.Pairing;
using Nexus.Protocol;
using Nexus.QuietMode;
using System.Security.Cryptography;
using Nexus.Web;
using System.Collections.ObjectModel;

namespace Nexus.App;

public sealed class SessionModel : IDisposable, IWebBackend
{
    readonly Microsoft.UI.Dispatching.DispatcherQueue dispatcher;
    readonly object gate = new();
    readonly Queue<string> pendingNames = new();
    readonly Dictionary<Guid, string> fileNames = new();
    readonly Dictionary<Guid, (NearbyDevice Device, DateTimeOffset Seen)> keptDevices = new();
    readonly System.Collections.Concurrent.ConcurrentDictionary<Guid, string> peerNames = new();
    NexusClient? client;
    BluetoothNearby? radio;
    Nexus.Direct.DirectService? direct;
    readonly CancellationTokenSource stopPresence = new();
    Task presenceRefresh = Task.CompletedTask;
    public Func<string, CancellationToken, Task<bool>>? ApproveDirect { get; set; }
    public Func<bool>? DirectBusy { get; set; }
    public bool DirectAvailable => direct is not null && client is not null;
    DeviceDetailStore? details;
    NearbyDevice? selected;
    bool disposed;

    public SessionModel(Microsoft.UI.Dispatching.DispatcherQueue dispatcher)
    {
        this.dispatcher = dispatcher;
        saveDirectory = LoadSaveFolder();
    }

    public ObservableCollection<NearbyDevice> Devices { get; } = new();
    /// The app's clipboard policy for Nexus Web, read on a core thread.
    public Func<int, Guid, bool>? WebPolicy { get; set; }
    /// Nexus Web screen, input, media, and sound events from the core. Comes on the core's thread.
    public Action<NexusEvent>? WebEvent { get; set; }
    public volatile bool WebClipboardEnabled = true;
    public ObservableCollection<TrustedDeviceRecord> Trusted { get; } = new();
    public ObservableCollection<FindPeer> FindPeers { get; } = new();
    public bool DevicePageOpen { get; set; }
    public ObservableCollection<string> Lines { get; } = new();
    public string StartupError { get; private set; } = "";
    public string StatusMessage { get; private set; } = "";
    public string DeviceName { get; private set; } = "";
    public Guid LocalId { get; private set; }
    /// A copy from another device: the sender and the text.
    public event Action<Guid, string>? ClipboardArrived;
    /// A copied photo from another device: the sender and the file it was saved to.
    public event Action<Guid, string>? ClipboardImageArrived;
    /// Files dragged over with Shared pointer are stored: the computer and the dragged items.
    public event Action<Guid, string[]>? DragFilesArrived;
    /// The devices trusted now, after the trust list changed (a pairing, Remove, Block, or another device
    /// forgetting this one). The screen host lets go of any viewer that is no longer among them.
    public event Action<IReadOnlyCollection<Guid>>? TrustedChanged;
    public event Action<Guid>? PairingRemoved;

    string? dataDirectory;
    readonly HashSet<Guid> cancelRequested = new();
    readonly HashSet<Guid> loggedTransfer = new();
    readonly HashSet<Guid> seenDevices = new();
    readonly Dictionary<Guid, string[]> rememberedCapabilities = new();
    readonly Dictionary<Guid, DateTimeOffset> statusAsked = new();
    DateTimeOffset devicePageAsked;
    readonly Dictionary<Guid, TransferSnapshot> transfers = new();
    long lastProgressUi;
    public TransferSnapshot? ActiveTransfer => transfers.Values.FirstOrDefault(item => !item.Phase.IsTerminal()) ?? transfers.Values.LastOrDefault();
    public IReadOnlyList<TransferSnapshot> Transfers => transfers.Values.ToList();
    public event Action? Changed;
    public NearbyDevice? Selected => selected;
    public bool IsRunning => client is not null;
    public byte[]? DevicePublicKey()
    {
        try
        {
            return client?.PublicKey();
        }
        catch (Exception)
        {
            return null;
        }
    }

    /// The rotating id announced instead of this PC's device id.
    public Guid? PresenceId()
    {
        try
        {
            return client?.PresenceId();
        }
        catch (NexusException)
        {
            return null;
        }
    }

    /// The trusted device behind an announced id, or the id itself.
    public Guid ResolvePresence(Guid id) => client?.ResolvePresence(id) ?? id;

    internal void SendQuietBluetooth(QuietState state)
    {
        if (radio is null || PresenceId() is not Guid presence) return;
        foreach (var peer in Trusted.Where(p => p.State == TrustState.Trusted && p.Platform == DevicePlatform.Ios))
        {
            if (AgreeUdp(peer.DeviceId, Encoding.ASCII.GetBytes(QuietBluetooth.Context)) is not { Length: 32 } key) continue;
            var packet = QuietBluetooth.Seal(presence, state, FeatureWire.Now(), key, RandomNumberGenerator.GetBytes(12));
            radio.SendQuiet(peer.DeviceId, packet);
        }
    }

    internal void StopQuietBluetooth() => radio?.ClearQuiet();

    internal Action<QuietState>? OnQuietBluetooth { get; set; }

    void ReceiveBluetooth(byte[] packet)
    {
        if (!QuietBluetooth.IsQuiet(packet))
        {
            ReceiveFind(packet);
            return;
        }
        dispatcher.TryEnqueue(() =>
        {
            var sender = ResolvePresence(new Guid(packet.AsSpan(4, 16), bigEndian: true));
            if (!Trusted.Any(p => p.DeviceId == sender && p.State == TrustState.Trusted && p.Platform == DevicePlatform.Ios)) return;
            var key = AgreeUdp(sender, Encoding.ASCII.GetBytes(QuietBluetooth.FromIosContext));
            if (key is not null && QuietBluetooth.Open(packet, FeatureWire.Now(), key) is { } state)
                OnQuietBluetooth?.Invoke(state);
        });
    }

    /// The key of one screen or pointer session. The core decides, from its own trust store, whether `id` is
    /// trusted: the window's list also holds blocked devices, and a blocked laptop kept getting the key.
    public byte[]? AgreeUdp(Guid id, byte[] context)
    {
        if (client is null || context.Length == 0)
        {
            return null;
        }

        try
        {
            return client.UdpKey(id, context);
        }
        catch (Exception)
        {
            return null;
        }
    }

    public Func<PairingPrompt, Task<bool>>? PromptAsync { get; set; }
    /// The code this PC shows while the device it asked to pair decides.
    public NexusEvent.PairingCode? PairingCode { get; private set; }

    public void ClosePairingCode()
    {
        PairingCode = null;
        Changed?.Invoke();
    }

    void HidePairingCode(Guid id)
    {
        if (PairingCode?.Id != id)
        {
            return;
        }

        PairingCode = null;
        Changed?.Invoke();
    }
    public Func<IncomingOffer, Task<IncomingDecision>>? IncomingAsync { get; set; }
    /// Offers waiting for an answer. The window marks the one it shows, and a withdrawn one closes its dialog.
    public OfferLine Offers { get; } = new();

    string? saveDirectory;
    public string? SaveDirectory
    {
        get => saveDirectory;
        set
        {
            saveDirectory = value;
            if (!string.IsNullOrWhiteSpace(value))
            {
                StoreSaveFolder(value);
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

    static string DownloadsFolder() => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");

    static string SaveFolderFile() => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "save-folder.txt");

    static string LoadSaveFolder()
    {
        try
        {
            var stored = File.ReadAllText(SaveFolderFile()).Trim();
            if (stored.Length > 0)
            {
                return stored;
            }
        }
        catch (Exception)
        {
        }

        return DownloadsFolder();
    }

    static void StoreSaveFolder(string path)
    {
        try
        {
            var file = SaveFolderFile();
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            File.WriteAllText(file, path);
        }
        catch (Exception)
        {
        }
    }

    public event Action<NexusMedia>? Media;
    /// A feature message from a trusted device: sender, feature, JSON. Comes on the core's thread.
    public event Action<Guid, string, string>? FeatureArrived;
    /// A trusted device was found, so a feature can greet it.
    public event Action<Guid>? DeviceAppeared;

    public event Action<Guid>? DeviceDeparted;
    /// A Nexus advertisement over Bluetooth and its signal. Comes on the radio's thread.
    public event Action<Guid, int>? Signal;
    /// Whether an incoming transfer is one this PC asked for, so it is taken without a prompt.
    public Func<Guid, bool>? TakesTransfer { get; set; }

    /// Kept here too, so a choice made before the radio started is not lost.
    bool watchSignal;

    public bool WatchSignal
    {
        get => watchSignal;
        set
        {
            watchSignal = value;
            if (radio is not null)
            {
                radio.WatchSignal = value;
            }
        }
    }

    /// The trusted device behind a Bluetooth address that is not a Nexus advertisement, for Lock when away.
    public Func<ulong, Guid?>? SignalOwner { get; set; }

    /// Sends one feature message. A failure goes to the log, not to the window: the pages say what is missing.
    public void SendFeature(Guid peer, string json)
    {
        try
        {
            client?.SendFeature(peer, json);
        }
        catch (NexusException exception)
        {
            Note($"[FEATURE] not sent: {exception.Message}");
        }
    }

    /// Opens this PC's sound stream to a device on the LAN.
    public bool OpenStream(Guid peer)
    {
        var device = Devices.FirstOrDefault(item => item.DeviceId == peer);
        if (client is null || device?.Lan is not { Host: { Length: > 0 } host, Port: int port })
        {
            StatusMessage = "The phone is not on this network.";
            Changed?.Invoke();
            return false;
        }

        try
        {
            client.OpenStream(host, (ushort)port, 48_000, 2);
            return true;
        }
        catch (NexusException exception)
        {
            StatusMessage = exception.UserMessage;
            Changed?.Invoke();
            return false;
        }
    }

    public void SendStream(ulong timestampUs, byte[] bytes, int length)
    {
        try
        {
            client?.SendStream(timestampUs, bytes, length);
        }
        catch (NexusException)
        {
        }
    }

    public void StopStream() => client?.StopStream();

    /// Clears the message line once it was read or closed.
    public void ClearStatus()
    {
        StatusMessage = "";
        Changed?.Invoke();
    }

    public void OpenMedia(string host, int port, bool video, bool audio, int maxWidth, int maxHeight, int maxFps)
    {
        if (client is null)
        {
            throw NexusException.From(5, "Nexus could not start.");
        }

        client.OpenMedia(host, (ushort)port, video, audio, (ushort)maxWidth, (ushort)maxHeight, (ushort)maxFps);
    }

    public void StopMedia() => client?.StopMedia();

    /// Tells the device that opened a camera/microphone session this PC's frame size and sound format.
    public void MediaReady(int width, int height, int fps, uint sampleRate, int channels)
    {
        try
        {
            client?.MediaReady((ushort)Math.Clamp(width, 0, ushort.MaxValue), (ushort)Math.Clamp(height, 0, ushort.MaxValue),
                (ushort)Math.Clamp(fps, 0, ushort.MaxValue), sampleRate, (ushort)Math.Clamp(channels, 0, ushort.MaxValue));
        }
        catch (Exception)
        {
        }
    }

    /// Sends one encoded camera frame or one microphone PCM block to the device that opened the session.
    public void MediaSend(bool video, bool keyframe, ulong timestampUs, byte[] bytes)
    {
        try
        {
            client?.MediaSend(video, (ushort)(keyframe ? 1 : 0), timestampUs, bytes);
        }
        catch (Exception)
        {
        }
    }

    public Task StartAsync()
    {
        DeviceName = Environment.MachineName;
        try
        {
            var data = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus");
            Directory.CreateDirectory(data);
            var save = string.IsNullOrWhiteSpace(saveDirectory) ? DownloadsFolder() : saveDirectory;
            Directory.CreateDirectory(save);
            dataDirectory = data;
            var core = new NexusClient(data, Environment.MachineName, save, false, false, false);
            if (WebPolicy is { } policy)
            {
                core.WebSetPolicy(policy);
            }
            details = new DeviceDetailStore(data);
            // "camera" and "microphone": this PC can send its own camera and microphone to a trusted computer,
            // which is how the Media pages of the other computer tell this PC apart from one that cannot.
            core.SetCapabilities("file-transfer,clipboard,device-context,battery,find-device,camera,microphone," + string.Join(",", FeatureName.All));
            core.Event += OnEvent;
            core.Media += notice => Media?.Invoke(notice);
            core.Start();
            client = core;
            var identity = core.Identity();
            DeviceName = identity.Name;
            LocalId = identity.Id;
            radio = new BluetoothNearby(core);
            direct = new Nexus.Direct.DirectService(core, radio.PrepareDirectAsync);
            if (ApproveDirect is { } approve)
                radio.DirectReceiver = new Nexus.Direct.DirectReceiver(core, approve, direct.Request);
            radio.OnDiagnostic = Note;
            radio.OnFind = ReceiveBluetooth;
            radio.OnSignal = (id, rssi) => Signal?.Invoke(id, rssi);
            radio.SignalOwner = address => SignalOwner?.Invoke(address);
            radio.WatchSignal = watchSignal;
            radio.Start(identity.Id, identity.Name);
            Refresh();
            _ = PollAsync();
        }
        catch (Exception exception)
        {
            StartupError = exception switch
            {
                NexusException nexus => nexus.UserMessage,
                DllNotFoundException => "Nexus could not start. nexus_ffi.dll is not next to the app.",
                _ => "Nexus could not start.",
            };
        }

        Changed?.Invoke();
        return Task.CompletedTask;
    }

    bool updating;

    public void Select(NearbyDevice? device)
    {
        if (updating)
        {
            return;
        }

        if (selected?.DeviceId == device?.DeviceId)
        {
            return;
        }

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

        TransferChime.Sending();
        var core = client;
        var device = selected;
        foreach (var file in files)
        {
            var path = file;
            _ = Task.Run(() => SendOne(core, device, path));
        }

        return Task.CompletedTask;
    }

    /// Sends files dragged across the screen edge. The other computer drops them where the button comes up.
    public void SendDrag(Guid id, IReadOnlyList<string> files)
    {
        var device = Devices.FirstOrDefault(item => item.DeviceId == id);
        if (client is null || device is null || !device.CanSendFiles || files.Count == 0)
        {
            return;
        }

        if (device.Platform is DevicePlatform.Ios or DevicePlatform.Android)
        {
            return;
        }

        var core = client;
        var paths = files.ToArray();
        _ = Task.Run(() =>
        {
            try
            {
                lock (gate)
                {
                    foreach (var path in paths)
                    {
                        pendingNames.Enqueue(Path.GetFileName(path));
                    }
                }

                var peer = ConnectForSend(core, device);
                core.SendDrag(paths, Guid.NewGuid(), peer);
                dispatcher.TryEnqueue(Refresh);
            }
            catch (Exception exception)
            {
                if (exception is NexusException nexus && nexus.UserMessage.Equals("cancelled", StringComparison.OrdinalIgnoreCase))
                {
                    return;
                }

                var message = exception is NexusException failed ? failed.UserMessage : "The files could not be sent.";
                Note(message);
                dispatcher.TryEnqueue(() =>
                {
                    StatusMessage = message;
                    Changed?.Invoke();
                });
            }
        });
    }

    /// The button came up here before dragged files arrived. Keep them in the save folder.
    public void KeepDropped(IReadOnlyList<string> paths)
    {
        var folder = string.IsNullOrWhiteSpace(saveDirectory) ? DownloadsFolder() : saveDirectory;
        Directory.CreateDirectory(folder);
        var kept = 0;
        foreach (var path in paths)
        {
            var name = Path.GetFileName(path);
            var target = Path.Combine(folder, name);
            for (var copy = 2; File.Exists(target) || Directory.Exists(target); copy++)
            {
                target = Path.Combine(folder, $"{Path.GetFileNameWithoutExtension(name)} ({copy}){Path.GetExtension(name)}");
            }

            try
            {
                if (Directory.Exists(path))
                {
                    Directory.Move(path, target);
                }
                else
                {
                    File.Move(path, target);
                }

                kept++;
            }
            catch (IOException)
            {
            }
            catch (UnauthorizedAccessException)
            {
            }
        }

        if (kept > 0)
        {
            Note($"[TRANSFER] kept {kept} dragged item(s) in {folder}");
            StatusMessage = $"Saved to {Path.GetFileName(folder)}: the button came up before the copy finished.";
            Changed?.Invoke();
        }
    }

    public void SendClipboard(Guid deviceId, string text)
    {
        if (client is null)
        {
            throw new InvalidOperationException("Nexus is not running.");
        }

        if (string.IsNullOrEmpty(text) || Encoding.UTF8.GetByteCount(text) > 200 * 1024 * 1024)
        {
            throw new InvalidOperationException("That text is too long to sync.");
        }

        var core = client;
        try
        {
            core.SendClipboard(text, deviceId);
        }
        catch (NexusException exception) when ((exception.Status == 4 || exception.Status == 5) && (exception.Message.Contains("not connected", StringComparison.Ordinal) || exception.Message.Contains("session closed", StringComparison.Ordinal)))
        {
            var peer = core.ConnectDevice(deviceId);
            core.SendClipboard(text, peer);
        }
    }

    public void SendClipboardImage(Guid deviceId, byte[] png)
    {
        if (client is null)
        {
            throw new InvalidOperationException("Nexus is not running.");
        }

        if (png.Length == 0 || png.Length > 200 * 1024 * 1024)
        {
            throw new InvalidOperationException("That photo is too large to sync.");
        }

        var core = client;
        try
        {
            core.SendClipboardImage(png, deviceId);
        }
        catch (NexusException exception) when ((exception.Status == 4 || exception.Status == 5) && (exception.Message.Contains("not connected", StringComparison.Ordinal) || exception.Message.Contains("session closed", StringComparison.Ordinal)))
        {
            var peer = core.ConnectDevice(deviceId);
            core.SendClipboardImage(png, peer);
        }
    }

    Guid ConnectForSend(NexusClient core, NearbyDevice device)
    {
        // A browser paired through Nexus Web is delivered by the core through its local HTTPS session.
        if (device.Platform == DevicePlatform.Web) return device.DeviceId;
        if (core.DirectActive(device.DeviceId)) return device.DeviceId;
        if (device.CanTryDirect && direct != null)
        {
            var route = core.DirectPlan(device.DeviceId);
            if (route == NexusClient.DirectRoute.Lan) return core.ConnectDevice(device.DeviceId);
            if (route == NexusClient.DirectRoute.Connected) return device.DeviceId;
            if (route != NexusClient.DirectRoute.Host) throw new InvalidOperationException();
            var connected = direct.Request(device.DeviceId).GetAwaiter().GetResult();
            if (connected == Guid.Empty) throw new InvalidOperationException();
            return connected;
        }
        if (device.Online && device.Lan?.Host is { Length: > 0 } host && device.Lan.Port is int port and > 0)
        {
            try
            {
                return core.Connect(host, (ushort)port);
            }
            catch (NexusException)
            {
            }
        }

        return core.ConnectDevice(device.DeviceId);
    }

    /// Opens a direct route for a feature such as media or a screen. The request runs off the window thread.
    public Task<Guid> OpenDirectRoute(Guid deviceId)
    {
        var core = client;
        var device = Devices.FirstOrDefault(item => item.DeviceId == deviceId);
        if (core is null || device is null || direct is null)
        {
            return Task.FromResult(Guid.Empty);
        }

        return Task.Run(() =>
        {
            try
            {
                return ConnectForSend(core, device);
            }
            catch (Exception)
            {
                return Guid.Empty;
            }
        });
    }

    void SendOne(NexusClient core, NearbyDevice device, string path)
    {
        try
        {
            lock (gate)
            {
                pendingNames.Enqueue(Path.GetFileName(path));
            }

            var peer = ConnectForSend(core, device);
            core.SendFile(path, peer);
            dispatcher.TryEnqueue(Refresh);
        }
        catch (Exception exception)
        {
            if (exception is NexusException nexus && nexus.UserMessage.Equals("cancelled", StringComparison.OrdinalIgnoreCase))
            {
                return;
            }

            var message = exception is NexusException failed ? failed.UserMessage : "The file could not be sent.";
            var fileName = Path.GetFileName(path);
            Note(message);
            dispatcher.TryEnqueue(() =>
            {
                StatusMessage = message;
                foreach (var transfer in transfers.Values)
                {
                    if (transfer.FileName == fileName && !transfer.Phase.IsTerminal())
                    {
                        transfer.Phase = TransferPhase.Failed;
                        transfer.StatusText = message;
                    }
                }

                Changed?.Invoke();
            });
        }
    }

    public void CancelTransfer()
    {
        client?.Cancel();
    }

    public void DismissTransfer(Guid id)
    {
        transfers.Remove(id);
        Changed?.Invoke();
    }

    public void CancelTransfer(Guid id)
    {
        cancelRequested.Add(id);
        client?.CancelTransfer(id);
        if (Offers.Withdraw(id))
        {
            try
            {
                client?.DecideTransfer(id, false);
            }
            catch (NexusException)
            {
            }
        }
        if (transfers.TryGetValue(id, out var transfer))
        {
            transfer.Phase = TransferPhase.Cancelled;
            transfer.StatusText = "Cancelled";
        }

        Changed?.Invoke();
    }

    public Guid? Trusting { get; private set; }
    public bool QualityChecking { get; private set; }
    public Guid? QualityFailedFor { get; private set; }

    public void ConnectDirect(Guid deviceId)
    {
        if (Devices.Any(device => device.DeviceId == deviceId && device.Trust == TrustState.Trusted && device.CanTryDirect))
        {
            TrustDevice(deviceId);
        }
    }

    /// <summary>Route and measured quality for a device page, or null when the core cannot answer.</summary>
    public NexusConnectionQuality? QualityOf(Guid deviceId)
    {
        try
        {
            return client?.Quality(deviceId);
        }
        catch (NexusException)
        {
            return null;
        }
    }

    /// <summary>Connects if needed and pings the device on a worker thread, then redraws its page.</summary>
    public void MeasureQuality(Guid deviceId)
    {
        var core = client;
        if (core is null || QualityChecking)
        {
            return;
        }

        QualityChecking = true;
        QualityFailedFor = null;
        Changed?.Invoke();
        Task.Run(() =>
        {
            var ok = true;
            try
            {
                core.MeasureQuality(deviceId);
            }
            catch (NexusException)
            {
                ok = false;
            }

            dispatcher.TryEnqueue(() =>
            {
                QualityChecking = false;
                QualityFailedFor = ok ? null : deviceId;
                Changed?.Invoke();
            });
        });
    }

    /// Connecting asks the other device to allow this PC. Once it allows, both sides keep the key.
    public void TrustDevice(Guid deviceId)
    {
        var core = client;
        var device = Devices.FirstOrDefault(item => item.DeviceId == deviceId);
        if (core is null || device is null || Trusting is not null)
        {
            return;
        }

        Trusting = deviceId;
        StatusMessage = "Waiting for the other device to allow this connection.";
        Changed?.Invoke();
        var blePair = device.Trust == TrustState.Unknown && device.Online &&
            device.Transports.Contains(TransportKind.Bluetooth) && device.Lan is null && !device.CanTryDirect;
        var radioNearby = radio;
        Task.Run(() =>
        {
            string message;
            try
            {
                if (blePair)
                {
                    if (radioNearby is null) throw new InvalidOperationException();
                    using var cancel = new CancellationTokenSource(TimeSpan.FromSeconds(160));
                    radioNearby.PairAsync(deviceId, cancel.Token).GetAwaiter().GetResult();
                }
                else
                {
                    ConnectForSend(core, device);
                }
                message = "";
            }
            catch (Exception exception)
            {
                message = blePair ? "The device could not be confirmed."
                    : device.CanTryDirect && !Nexus.Direct.DirectHotspot.Available
                    ? "Wi-Fi is in use. Nexus Direct needs a free Wi-Fi adapter on this PC."
                    : device.CanTryDirect ? "Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices."
                    : exception is NexusException nexus ? nexus.UserMessage : "The device could not be confirmed.";
                Note(message);
            }

            dispatcher.TryEnqueue(() =>
            {
                Trusting = null;
                StatusMessage = message;
                Refresh();
                Changed?.Invoke();
            });
        });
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

    /// Nexus Web: the core owns the local server; the window reads its JSON status and sends the person's choices.
    string IWebBackend.Status() => client?.WebStatus() ?? "";

    void IWebBackend.Start(ushort httpsPort, ushort bootstrapPort, bool advertise)
    {
        try
        {
            RequireClient().WebStart(httpsPort, bootstrapPort, advertise);
        }
        catch (NexusException error)
        {
            throw new WebOperationException(error.UserMessage);
        }
    }

    void IWebBackend.Autostart()
    {
        try
        {
            RequireClient().WebAutostart();
        }
        catch (NexusException error)
        {
            throw new WebOperationException(error.UserMessage);
        }
    }

    void IWebBackend.Stop()
    {
        try
        {
            RequireClient().WebStop();
        }
        catch (NexusException error)
        {
            throw new WebOperationException(error.UserMessage);
        }
    }

    string IWebBackend.RotateCode()
    {
        try
        {
            return RequireClient().WebRotateCode();
        }
        catch (NexusException error)
        {
            throw new WebOperationException(error.UserMessage);
        }
    }

    void IWebBackend.SetPermission(Guid deviceId, string name, bool allowed)
    {
        try
        {
            RequireClient().WebSetPermission(deviceId, name, allowed);
        }
        catch (NexusException error)
        {
            throw new WebOperationException(error.UserMessage);
        }
    }

    void IWebBackend.Disconnect(Guid deviceId)
    {
        try
        {
            RequireClient().WebDisconnect(deviceId);
        }
        catch (NexusException error)
        {
            throw new WebOperationException(error.UserMessage);
        }
    }

    void IWebBackend.Revoke(Guid deviceId)
    {
        try
        {
            RequireClient().WebRevoke(deviceId);
        }
        catch (NexusException error)
        {
            throw new WebOperationException(error.UserMessage);
        }
    }

    void IWebBackend.StopBrowserMedia()
    {
        try
        {
            RequireClient().WebStopBrowserMedia();
        }
        catch (NexusException error)
        {
            throw new WebOperationException(error.UserMessage);
        }
    }

    public void WebScreenFrame(byte[] bytes, ulong timestampUs, bool keyframe, ushort width, ushort height, ushort fps)
    {
        try
        {
            client?.WebScreenFrame(bytes, timestampUs, keyframe, width, height, fps);
        }
        catch (NexusException)
        {
        }
    }

    public void WebSoundAudio(ulong timestampUs, byte[] bytes)
    {
        try
        {
            client?.WebSoundAudio(timestampUs, bytes);
        }
        catch (NexusException)
        {
        }
    }

    public void WebReportError(string code, string message)
    {
        try
        {
            client?.WebReportError(code, message);
        }
        catch (NexusException)
        {
        }
    }

    NexusClient RequireClient() => client ?? throw new WebOperationException("Nexus is not running.");

    public void Dispose()
    {
        if (disposed)
        {
            return;
        }

        disposed = true;
        stopPresence.Cancel();
        FindTone.Stop();
        if (client is { } core && direct is { } service)
            _ = Task.WhenAll(presenceRefresh, service.StopAsync(), radio?.DirectReceiver?.StopAsync() ?? Task.CompletedTask)
                .ContinueWith(_ => { stopPresence.Dispose(); radio?.Dispose(); core.Dispose(); }, TaskScheduler.Default);
        else
        {
            stopPresence.Dispose();
            radio?.Dispose();
            client?.Dispose();
        }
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

    void OnEvent(NexusEvent ev)
    {
        switch (ev)
        {
            case NexusEvent.DeviceFound found:
                Detail($"[DISCOVERY] {found.Name} · {found.Platform}");
                dispatcher.TryEnqueue(() =>
                {
                    Refresh();
                    DeviceAppeared?.Invoke(found.Id);
                });
                break;
            case NexusEvent.Feature feature when feature.Json.Length > 0:
                FeatureArrived?.Invoke(feature.PeerId, feature.Name, feature.Json);
                break;
            case NexusEvent.WebScreen or NexusEvent.WebInput or NexusEvent.WebMedia or NexusEvent.WebSound:
                WebEvent?.Invoke(ev);
                break;
            case NexusEvent.DeviceLost lost:
                Detail("[DISCOVERY] a device left");
                dispatcher.TryEnqueue(() =>
                {
                    DeviceDeparted?.Invoke(lost.Id);
                    Refresh();
                });
                break;
            case NexusEvent.PairingCompleted completed:
                Note("[PAIRING] connected");
                dispatcher.TryEnqueue(() =>
                {
                    HidePairingCode(completed.Id);
                    Refresh();
                });
                break;
            case NexusEvent.PairingCode code:
                Note($"[PAIRING] waiting for {code.Name} to allow, code {code.Code}");
                dispatcher.TryEnqueue(() =>
                {
                    PairingCode = code;
                    Changed?.Invoke();
                });
                break;
            case NexusEvent.PairingRejected rejected:
                dispatcher.TryEnqueue(() => HidePairingCode(rejected.Id));
                break;
            case NexusEvent.TrustChanged trust:
                Note($"[PAIRING] trust {trust.State}");
                dispatcher.TryEnqueue(() =>
                {
                    if (trust.State == "removed")
                    {
                        PairingRemoved?.Invoke(trust.Id);
                    }
                    Refresh();
                });
                break;
            case NexusEvent.PairingRequested pairing:
                Note($"[PAIRING] {pairing.Name} wants to connect");
                // Asked without holding the core's event thread: while the question is up, progress,
                // the clipboard, Find device, and the device list keep coming.
                _ = DecidePairingAsync(pairing);
                break;
            case NexusEvent.TransferRequested incoming:
                Remember(incoming.TransferId, incoming.FileName);
                Note($"[TRANSFER] incoming {incoming.FileName}");
                dispatcher.TryEnqueue(() =>
                {
                    transfers[incoming.TransferId] = Snapshot(incoming.TransferId, incoming.FileName, 0, (long)incoming.Bytes, 0, null, TransferPhase.WaitingForAcceptance, "Waiting", TransferDirection.Incoming);
                    TransferChime.Receiving();
                    Changed?.Invoke();
                });
                if (TakesTransfer?.Invoke(incoming.PeerId) == true)
                {
                    try
                    {
                        client?.DecideTransfer(incoming.TransferId, true);
                    }
                    catch (NexusException exception)
                    {
                        Post(exception.UserMessage);
                    }

                    break;
                }

                Offers.Add(incoming.TransferId);
                _ = DecideIncomingAsync(incoming);
                break;
            case NexusEvent.Progress progress:
                if (cancelRequested.Contains(progress.Transfer.Id))
                {
                    break;
                }

                var file = NameFor(progress.Transfer.Id, progress.Transfer.FileName);
                if (loggedTransfer.Add(progress.Transfer.Id))
                {
                    Note($"[TRANSFER] {file}");
                }
                dispatcher.TryEnqueue(() =>
                {
                    if (cancelRequested.Contains(progress.Transfer.Id))
                    {
                        return;
                    }

                    if (transfers.TryGetValue(progress.Transfer.Id, out var existing) && existing.Phase.IsTerminal())
                    {
                        return;
                    }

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
                    var now = Environment.TickCount64;
                    if (now - lastProgressUi < 150)
                    {
                        return;
                    }

                    lastProgressUi = now;
                    Changed?.Invoke();
                });
                break;
            case NexusEvent.Completed completed:
                Note("[TRANSFER] completed");
                dispatcher.TryEnqueue(() =>
                {
                    // Only a received transfer has saved paths. A trusted device sends without asking,
                    // so the transfer may not have been marked incoming yet.
                    if (completed.Paths.Length > 0 && transfers.TryGetValue(completed.TransferId, out var saved))
                    {
                        saved.Direction = TransferDirection.Incoming;
                        saved.SavedPaths = completed.Paths;
                    }

                    Finish(completed.TransferId, TransferPhase.Completed, "Completed");
                });
                break;
            case NexusEvent.Failed failed:
                Offers.Withdraw(failed.TransferId);
                if (cancelRequested.Contains(failed.TransferId))
                {
                    dispatcher.TryEnqueue(() => Finish(failed.TransferId, TransferPhase.Cancelled, "Cancelled"));
                    break;
                }

                Note($"[ERROR] {failed.Message}");
                dispatcher.TryEnqueue(() => Finish(failed.TransferId, TransferPhase.Failed, failed.Message));
                break;
            case NexusEvent.Cancelled cancelled:
                Offers.Withdraw(cancelled.TransferId);
                Note("[TRANSFER] cancelled");
                dispatcher.TryEnqueue(() => Finish(cancelled.TransferId, TransferPhase.Cancelled, "Cancelled"));
                break;
            case NexusEvent.Clipboard clipboard when clipboard.Text.Length > 0:
                dispatcher.TryEnqueue(() => ClipboardArrived?.Invoke(clipboard.Id, clipboard.Text));
                break;
            case NexusEvent.Find find when find.Packet.Length > 0:
                ReceiveFind(find.Packet);
                break;
            case NexusEvent.DragFiles drag when drag.Paths.Length > 0:
                Note($"[TRANSFER] dragged {drag.Paths.Length} item(s) ready to drop");
                DragFilesArrived?.Invoke(drag.PeerId, drag.Paths);
                break;
            case NexusEvent.ClipboardImage image when image.Path.Length > 0:
                dispatcher.TryEnqueue(() => ClipboardImageArrived?.Invoke(image.Id, image.Path));
                break;
            case NexusEvent.DeviceStatusRequested requested:
                ReplyDeviceStatus(requested.Id);
                break;
            case NexusEvent.DeviceStatus status:
                SaveDeviceStatus(status);
                dispatcher.TryEnqueue(() => Changed?.Invoke());
                break;
            case NexusEvent.Error error when error.Message.Length > 0:
                Note(error.Message);
                var text = error.Message;
                dispatcher.TryEnqueue(() =>
                {
                    if (transfers.Values.Any(item => !item.Phase.IsTerminal()) && IsSideDisconnect(text))
                    {
                        return;
                    }

                    StatusMessage = text;
                    Changed?.Invoke();
                });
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
                if (transfer.Direction == TransferDirection.Incoming)
                {
                    TransferChime.Received();
                }
                else
                {
                    TransferChime.Sent();
                }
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

    async Task RefreshPresenceAsync(BluetoothNearby nearby, Guid seen)
    {
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(stopPresence.Token);
            timeout.CancelAfter(TimeSpan.FromSeconds(35));
            await nearby.PairAsync(seen, timeout.Token, refresh: true).ConfigureAwait(false);
            dispatcher.TryEnqueue(Refresh);
        }
        catch (Exception)
        {
            // A stale sighting or a peer without refresh support is normal.
        }
    }

    public void Refresh()
    {
        if (client is null)
        {
            return;
        }

        try
        {
            var selectedId = selected?.DeviceId;
            var live = client.Devices().Select(Map).OrderBy(device => device.DeviceId).ToArray();
            if (!disposed && presenceRefresh.IsCompleted && direct?.Busy != true && Trusting is null && radio is { } nearby && DirectBusy?.Invoke() != true &&
                live.Any(d => d.Trust == TrustState.Unknown && d.Transports.Contains(TransportKind.Bluetooth)))
            {
                var seen = client.PresenceRefreshCandidate();
                if (seen != Guid.Empty) presenceRefresh = Task.Run(() => RefreshPresenceAsync(nearby, seen));
            }
            foreach (var device in live.Where(d => d.Transports.Contains(TransportKind.Direct)))
                client.PollDirect(device.DeviceId, DirectBusy?.Invoke() == true);
            // The original first-contact Mac pairing uses the PC as BLE central.
            if (presenceRefresh.IsCompleted)
                direct?.Poll(live.Where(d => d.CanTryDirect && d.Platform == DevicePlatform.Macos && d.Trust == TrustState.Unknown)
                    .Select(d => d.DeviceId).ToArray());

            var trusted = client.Trusted().OrderBy(record => record.Id).ToArray();
            var found = DeviceRows.Keep(WithOffline(live, trusted), keptDevices, DateTimeOffset.UtcNow);
            Track(found);
            RequestDeviceDetails(found);
            var devicesSame = SameDevices(found);
            var trustedSame = SameTrusted(trusted);
            var findSame = SameFind(found);
            if (devicesSame && trustedSame && findSame)
            {
                return;
            }

            updating = true;
            if (!devicesSame)
            {
                DeviceRows.Apply(Devices, found);
                foreach (var device in Devices)
                {
                    peerNames[device.DeviceId] = device.DeviceName;
                }

                selected = Devices.FirstOrDefault(device => device.DeviceId == selectedId);
            }

            if (!findSame)
            {
                SyncFind(found);
            }

            if (!trustedSame)
            {
                TrustedChanged?.Invoke(trusted.Where(record => record.Trust == NexusTrust.Trusted).Select(record => record.Id).ToArray());
                Trusted.Clear();
                foreach (var record in trusted)
                {
                    var match = found.FirstOrDefault(device => device.DeviceId == record.Id);
                    Trusted.Add(new TrustedDeviceRecord
                    {
                        DeviceId = record.Id,
                        DeviceName = record.Name,
                        Platform = DevicePlatforms.TryFromWire(record.Platform, out var stored)
                            ? stored
                            : match?.Platform ?? DevicePlatform.Windows,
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
        }
        catch (NexusException exception)
        {
            StatusMessage = exception.UserMessage;
        }
        finally
        {
            updating = false;
        }

        Changed?.Invoke();
    }

    bool SameDevices(IReadOnlyList<NearbyDevice> found)
    {
        if (Devices.Count != found.Count)
        {
            return false;
        }

        for (var index = 0; index < found.Count; index++)
        {
            var current = Devices[index];
            var next = found[index];
            if (current.DeviceId != next.DeviceId
                || current.DeviceName != next.DeviceName
                || current.Summary != next.Summary
                || current.Lan?.Host != next.Lan?.Host
                || current.Lan?.Port != next.Lan?.Port
                || current.Trust != next.Trust
                || current.Online != next.Online)
            {
                return false;
            }
        }

        return true;
    }

    bool SameTrusted(IReadOnlyList<(Guid Id, string Name, string Fingerprint, NexusTrust Trust, string Platform)> trusted)
    {
        if (Trusted.Count != trusted.Count)
        {
            return false;
        }

        for (var index = 0; index < trusted.Count; index++)
        {
            var platformChanged = trusted[index].Platform.Length > 0 && Trusted[index].Platform.ToWire() != trusted[index].Platform;
            if (Trusted[index].DeviceId != trusted[index].Id || Trusted[index].DeviceName != trusted[index].Name || Trusted[index].State != MapTrust(trusted[index].Trust) || platformChanged)
            {
                return false;
            }
        }

        return true;
    }

    static TrustState MapTrust(NexusTrust trust) => trust switch
    {
        NexusTrust.Trusted => TrustState.Trusted,
        NexusTrust.Blocked => TrustState.Blocked,
        _ => TrustState.Unknown,
    };

    NearbyDevice Map(NexusDevice device)
    {
        var transports = new HashSet<TransportKind>();
        var viaDirect = client?.DirectActive(device.Id) == true;
        if (viaDirect) transports.Add(TransportKind.Direct);
        if ((viaDirect || device.Lan) && device.Host.Length > 0 && device.Port > 0)
        {
            transports.Add(TransportKind.LocalNetwork);
        }

        if (device.Bluetooth)
        {
            transports.Add(TransportKind.Bluetooth);
        }

        DevicePlatforms.TryFromWire(device.Platform, out var platform);
        var names = device.Capabilities.ToArray();
        if (rememberedCapabilities.TryGetValue(device.Id, out var previous)
            && previous.Contains("device-context")
            && !names.Contains("device-context"))
        {
            names = previous;
        }
        else
        {
            rememberedCapabilities[device.Id] = names;
        }

        // A Bluetooth sighting of a phone in the background has no name. The name already shown,
        // or the trusted one, stays instead of a placeholder.
        var name = device.Name;
        if (string.IsNullOrWhiteSpace(name))
        {
            name = peerNames.TryGetValue(device.Id, out var shown) && !string.IsNullOrWhiteSpace(shown)
                ? shown
                : Trusted.FirstOrDefault(record => record.DeviceId == device.Id)?.DeviceName ?? "";
        }

        if (string.IsNullOrWhiteSpace(name))
        {
            name = "Nexus";
        }

        return new NearbyDevice
        {
            DeviceId = device.Id,
            DeviceName = name,
            Platform = platform,
            ProtocolVersion = 1,
            PublicKeyX963 = Array.Empty<byte>(),
            Capabilities = names.Select(item => new Capability(item)).ToArray(),
            Transports = transports,
            Lan = (viaDirect || device.Lan) && device.Host.Length > 0 ? new LanService
            {
                Name = name,
                Type = "_nexus._tcp",
                Domain = "local.",
                Host = device.Host,
                Port = device.Port,
            } : null,
            Trust = device.Trust switch
            {
                NexusTrust.Trusted => TrustState.Trusted,
                NexusTrust.Blocked => TrustState.Blocked,
                _ => TrustState.Unknown,
            },
            LastSeen = DateTimeOffset.UtcNow,
            Online = device.Online,
        };
    }

    NearbyDevice[] WithOffline(NearbyDevice[] live, IReadOnlyList<(Guid Id, string Name, string Fingerprint, NexusTrust Trust, string Platform)> trusted)
    {
        var present = live.Select(device => device.DeviceId).ToHashSet();
        var merged = live.ToList();
        foreach (var record in trusted)
        {
            if (record.Trust != NexusTrust.Trusted || record.Id == LocalId || present.Contains(record.Id))
            {
                continue;
            }

            DevicePlatforms.TryFromWire(record.Platform, out var platform);
            merged.Add(new NearbyDevice
            {
                DeviceId = record.Id,
                DeviceName = record.Name,
                Platform = platform,
                ProtocolVersion = 1,
                PublicKeyX963 = Array.Empty<byte>(),
                Capabilities = Array.Empty<Capability>(),
                Transports = new HashSet<TransportKind>(),
                Trust = TrustState.Trusted,
                LastSeen = DateTimeOffset.UtcNow,
                Online = false,
            });
        }

        return merged.ToArray();
    }

    void RequestDeviceDetails(IReadOnlyList<NearbyDevice> devices)
    {
        var now = DateTimeOffset.UtcNow;
        var pageDue = DevicePageOpen && (devicePageAsked == default || now - devicePageAsked >= TimeSpan.FromSeconds(30));
        if (pageDue)
        {
            devicePageAsked = now;
        }

        if (!DevicePageOpen)
        {
            devicePageAsked = default;
        }

        foreach (var device in devices)
        {
            if (device.Trust != TrustState.Trusted || !device.Online || device.DeviceId == LocalId || !DeviceFacts.Shares(device.Capabilities.Select(item => item.RawValue)))
            {
                continue;
            }

            var saved = details?.Get(device.DeviceId);
            var age = saved is null ? TimeSpan.MaxValue : now - saved.Updated;
            var asked = statusAsked.TryGetValue(device.DeviceId, out var when) ? now - when : TimeSpan.MaxValue;
            if ((pageDue || saved is null || age >= TimeSpan.FromSeconds(30)) && asked >= TimeSpan.FromSeconds(2))
            {
                statusAsked[device.DeviceId] = now;
                try
                {
                    client?.RequestDeviceStatus(device.DeviceId);
                }
                catch (NexusException)
                {
                }
            }
        }
    }

    void ReplyDeviceStatus(Guid id)
    {
        var facts = DeviceFacts.Read();
        try
        {
            client?.ReplyDeviceStatus(id, facts.Model, facts.SystemName, facts.Percent ?? -1, facts.State);
        }
        catch (NexusException exception)
        {
            Post(exception.UserMessage);
        }
    }

    void SaveDeviceStatus(NexusEvent.DeviceStatus status)
    {
        details?.Put(status.Id, new DeviceDetail
        {
            Model = status.Model,
            SystemName = status.SystemName,
            Percent = status.BatteryPercent,
            State = string.IsNullOrEmpty(status.BatteryState) ? "none" : status.BatteryState,
            Updated = DateTimeOffset.UtcNow,
        });
    }

    public IReadOnlyList<DeviceCard> DeviceCards()
    {
        var local = DeviceFacts.Read();
        var cards = new List<DeviceCard>
        {
            new(DeviceName, DevicePlatform.Windows, "This PC", local.Model, local.SystemName, local.Percent, local.State, ""),
        };
        foreach (var device in Devices.Where(item => item.Trust == TrustState.Trusted && item.DeviceId != LocalId))
        {
            var saved = details?.Get(device.DeviceId);
            if (saved is not null)
            {
                var percent = saved.Percent < 0 ? (int?)null : saved.Percent;
                cards.Add(new DeviceCard(device.DeviceName, device.Platform, $"Updated {saved.Updated.ToLocalTime():t}", saved.Model, saved.SystemName, percent, saved.State, ""));
            }
            else if (DeviceFacts.Shares(device.Capabilities.Select(item => item.RawValue)))
            {
                cards.Add(new DeviceCard(device.DeviceName, device.Platform, "", "", "", null, "none", "Waiting for details."));
            }
            else
            {
                cards.Add(new DeviceCard(device.DeviceName, device.Platform, "", "", "", null, "none", "This device does not share its details."));
            }
        }

        return cards;
    }

    /// Raised on the window thread when a device this PC rang stopped its sound there, so its Find tile resets.
    public event Action<Guid>? FindAnswered;

    /// Devices this PC rang, and when. A stop that comes back from one of them within the ring is its answer.
    readonly Dictionary<Guid, DateTime> findsOut = new();

    /// The device that started the sound playing on this PC now. Stopping it here sends the stop back to it.
    Guid? findRinger;

    public void PlayFind(Guid id)
    {
        findsOut[id] = DateTime.UtcNow;
        SendFind(id, true);
    }

    public void StopFind(Guid id)
    {
        findsOut.Remove(id);
        SendFind(id, false);
    }

    /// Stop on this PC: ends the sound and tells the device that rang, so its button goes back to Find.
    public void StopFindHere()
    {
        FindTone.Stop();
        if (findRinger is Guid ringer)
        {
            findRinger = null;
            SendFind(ringer, false);
        }
    }

    void SendFind(Guid id, bool play)
    {
        if (client is null || radio is null)
        {
            return;
        }

        byte[] packet;
        try
        {
            packet = client.SealFind(play);
        }
        catch (NexusException exception)
        {
            StatusMessage = exception.UserMessage;
            Changed?.Invoke();
            return;
        }

        // The same signed packet goes over Bluetooth and over the LAN. The first one to arrive starts the sound,
        // the other is dropped as a repeat. A locked iPhone still hears Bluetooth only.
        radio.Ring(id, packet);
        var core = client;
        _ = Task.Run(() =>
        {
            try
            {
                core.SendFind(packet, id);
            }
            catch (NexusException)
            {
            }
        });
    }

    void ReceiveFind(byte[] packet)
    {
        bool play;
        Guid sender;
        try
        {
            if (client is null)
            {
                return;
            }

            (play, sender) = client.OpenFindFrom(packet);
        }
        catch (NexusException)
        {
            return;
        }

        dispatcher.TryEnqueue(() =>
        {
            // A stop from a device this PC is ringing: its sound was stopped over there.
            if (!play && findsOut.Remove(sender, out var rang) && DateTime.UtcNow - rang < TimeSpan.FromSeconds(30))
            {
                FindAnswered?.Invoke(sender);
                return;
            }

            if (play)
            {
                findRinger = sender;
                FindTone.Play();
            }
            else
            {
                findRinger = null;
                FindTone.Stop();
            }
        });
    }

    static IEnumerable<NearbyDevice> Findable(IReadOnlyList<NearbyDevice> devices, Guid localId)
    {
        return devices.Where(device => device.Trust == TrustState.Trusted && device.Online && device.DeviceId != localId);
    }

    void SyncFind(IReadOnlyList<NearbyDevice> devices)
    {
        FindPeers.Clear();
        foreach (var device in Findable(devices, LocalId))
        {
            FindPeers.Add(new FindPeer(device.DeviceId, device.DeviceName));
        }
    }

    bool SameFind(IReadOnlyList<NearbyDevice> devices)
    {
        var peers = Findable(devices, LocalId).ToArray();
        if (peers.Length != FindPeers.Count)
        {
            return false;
        }

        for (var index = 0; index < peers.Length; index++)
        {
            if (FindPeers[index].Id != peers[index].DeviceId || FindPeers[index].Name != peers[index].DeviceName)
            {
                return false;
            }
        }

        return true;
    }

    void Track(IReadOnlyList<NearbyDevice> found)
    {
        foreach (var device in found)
        {
            if (seenDevices.Add(device.DeviceId))
            {
                Detail($"Found {device.DeviceName} · {device.Summary}");
            }
        }

        foreach (var id in seenDevices.Where(id => found.All(device => device.DeviceId != id)).ToArray())
        {
            seenDevices.Remove(id);
            Detail($"Lost {peerNames.GetValueOrDefault(id, "device")}");
        }
    }

    static bool IsSideDisconnect(string message) =>
        message.Contains("os error 10054", StringComparison.OrdinalIgnoreCase)
        || message.Contains("os error 10053", StringComparison.OrdinalIgnoreCase)
        || message.Contains("forcibly closed", StringComparison.OrdinalIgnoreCase)
        || message.Contains("connection reset", StringComparison.OrdinalIgnoreCase)
        || message.Contains("разорвал", StringComparison.OrdinalIgnoreCase);

    void Note(string message) => Append(message, false);

    /// Discovery chatter: kept in the log only while Verbose is on in Settings › About › Log.
    void Detail(string message)
    {
        if (Verbose)
        {
            Append(message, false);
        }
    }

    static string VerboseFile => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "log-verbose.txt");

    bool? verbose;

    /// The Verbose switch of the log window: devices found and lost are logged too. Kept between runs.
    public bool Verbose
    {
        get
        {
            if (verbose is null)
            {
                try { verbose = File.Exists(VerboseFile) && File.ReadAllText(VerboseFile).Trim() == "on"; }
                catch (Exception) { verbose = false; }
            }

            return verbose.Value;
        }
        set
        {
            verbose = value;
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(VerboseFile)!);
                File.WriteAllText(VerboseFile, value ? "on" : "off");
            }
            catch (Exception)
            {
            }
        }
    }

    /// The model, the system, and the battery a device last told this PC, or null before it did.
    public DeviceDetail? DetailOf(Guid id) => details?.Get(id);

    void Post(string message) => Append(message, true);

    void Append(string message, bool status) => dispatcher.TryEnqueue(() =>
    {
        Lines.Add($"{DateTime.Now:HH:mm:ss}  {message}");
        while (Lines.Count > 200)
        {
            Lines.RemoveAt(0);
        }

        if (status)
        {
            StatusMessage = message;
        }

        Changed?.Invoke();
    });

    async Task DecidePairingAsync(NexusEvent.PairingRequested pairing)
    {
        var accepted = await AskPairingAsync(new PairingPrompt
        {
            DeviceId = pairing.Id,
            DeviceName = pairing.Name,
            Platform = pairing.Platform,
            FingerprintHex = pairing.Fingerprint,
            Code = pairing.Code,
        }).ConfigureAwait(false);
        try
        {
            client?.DecidePairing(pairing.Id, accepted);
        }
        catch (NexusException exception)
        {
            Post(exception.UserMessage);
        }

        dispatcher.TryEnqueue(Refresh);
    }

    async Task DecideIncomingAsync(NexusEvent.TransferRequested incoming)
    {
        var decision = await AskIncomingAsync(new IncomingOffer
        {
            TransferId = incoming.TransferId,
            PeerName = peerNames.GetValueOrDefault(incoming.PeerId, "Device"),
            PeerId = incoming.PeerId,
            Files = new[] { new IncomingFile { Index = 0, Filename = incoming.FileName, Size = (long)incoming.Bytes, MimeType = "application/octet-stream" } },
        }).ConfigureAwait(false);

        // Withdrawn by the sender while the question was up: there is nothing left to answer.
        if (!Offers.Answer(incoming.TransferId))
        {
            return;
        }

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
    }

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

public sealed record FindPeer(Guid Id, string Name);

/// One card on the Device info page. Caption is the line under the name; Note replaces the facts while
/// there are none yet. Texts are English; the window translates them where it draws them.
public readonly record struct DeviceCard(string Title, DevicePlatform Platform, string Caption, string Model, string SystemName, int? Percent, string State, string Note);
